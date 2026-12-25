//! MajorClust (Stein and Niggemann 1999; Stein and Busch 2005, section 2.2) on a similarity graph of the rows.
//! The default similarity is the centred cosine.
//!
//! Pure Rust without PostgreSQL calls and without crates. Run the tests with:
//! `rustc --edition 2024 --test src/cluster.rs -o /tmp/cluster_test && /tmp/cluster_test`

use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

/// Weights are integers, so sums do not depend on the order of the additions.
const WEIGHT_SCALE: f64 = (1 << 20) as f64;
/// A centred vector shorter than this contains only rounding errors.
const MIN_LENGTH: f64 = 1e-6;
const MAX_PASSES: usize = 200;
const BLOCK_ROWS: usize = 32;
/// Smaller selections take milliseconds, so threads do not help them.
const MIN_ROWS_FOR_THREADS: usize = 1000;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Row {
    /// 1 is the largest cluster.
    pub cluster_id: i32,
    pub cluster_size: i32,
    pub degree: i32,
    pub attraction: f64,
    /// `None` if the row has no edges.
    pub share: Option<f64>,
    /// The other cluster with the highest attraction, and that attraction.
    pub next: Option<(i32, f64)>,
}

/// Larger similarities get this weight. It prevents an overflow of the sums.
const MAX_SIMILARITY: f64 = 1e6;

/// How two rows are compared. A larger value is always more similar.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum Similarity {
    /// Cosine of the angle. Ignores the length of the vectors.
    #[default]
    Cosine,
    /// Inner product. A longer vector is more similar.
    Dot,
    /// `1 / (1 + distance)` with the straight-line distance.
    Euclidean,
    /// `1 / (1 + distance)` with the sum of the absolute differences.
    Manhattan,
}

#[derive(Clone, Copy, Debug)]
pub struct Options {
    pub similarity: Similarity,
    /// The part of the mean of the rows that is subtracted first, from 0 to 1.
    /// Distances do not change with it.
    pub centering: f64,
    pub threshold: f64,
    pub max_neighbors: usize,
    /// Number of visit orders to try. The result with the highest expected density wins.
    pub restarts: usize,
    /// Threads that compare the pairs. The result does not depend on it.
    pub threads: usize,
}

/// Neighbours of each row as `(row, weight)`. Symmetric.
pub type Graph = Vec<Vec<(u32, i64)>>;

/// Clusters the rows of `vectors`, a row-major matrix with `dim` columns.
/// Calls `on_block` regularly, so that the caller can cancel the calculation.
pub fn cluster(
    mut vectors: Vec<f32>,
    dim: usize,
    options: Options,
    mut on_block: impl FnMut(),
) -> Vec<Row> {
    let identical = prepare(&mut vectors, dim, options);
    let (t, k) = (options.threshold as f32, options.max_neighbors);
    let threads = if vectors.len() / dim < MIN_ROWS_FOR_THREADS { 1 } else { options.threads };
    let graph = match options.similarity {
        Similarity::Cosine | Similarity::Dot => {
            neighbors(&vectors, dim, t, k, dot, threads, &mut on_block)
        }
        Similarity::Euclidean => neighbors(&vectors, dim, t, k, euclidean, threads, &mut on_block),
        Similarity::Manhattan => neighbors(&vectors, dim, t, k, manhattan, threads, &mut on_block),
    };
    let labels = match identical {
        Some(labels) => labels,
        None => best_labels(&graph, options.restarts, on_block),
    };
    summarize(&graph, &labels)
}

/// Changes the rows in place for the similarity.
///
/// Cosine: normalizes the rows, subtracts `centering` times their mean and normalizes again.
/// Dot: subtracts `centering` times the mean. Distances: no change.
/// For cosine and dot, zero vectors stay zero, so they get no edges.
///
/// If all non-zero rows are identical, centring leaves nothing to compare.
/// Then the result contains the final labels: one cluster for these rows.
fn prepare(vectors: &mut [f32], dim: usize, options: Options) -> Option<Vec<u32>> {
    let cosine = match options.similarity {
        Similarity::Cosine => true,
        Similarity::Dot => false,
        Similarity::Euclidean | Similarity::Manhattan => return None,
    };
    let mut mean = vec![0f64; dim];
    let mut nonzero = Vec::new();
    for (i, row) in vectors.chunks_exact_mut(dim).enumerate() {
        let used = if cosine { normalize(row, 0.0) } else { row.iter().any(|&x| x != 0.0) };
        if used {
            nonzero.push(i);
            mean.iter_mut().zip(&*row).for_each(|(m, x)| *m += *x as f64);
        }
    }
    if options.centering == 0.0 {
        return None;
    }
    let mut identical = true;
    for &i in &nonzero {
        let row = &mut vectors[i * dim..(i + 1) * dim];
        for (x, m) in row.iter_mut().zip(&mean) {
            *x = (*x as f64 - options.centering * (m / nonzero.len() as f64)) as f32;
        }
        identical &= if cosine {
            !normalize(row, MIN_LENGTH)
        } else {
            row.iter().all(|x| (x.abs() as f64) <= MIN_LENGTH)
        };
    }
    (identical && !nonzero.is_empty()).then(|| {
        let mut labels: Vec<u32> = (0..(vectors.len() / dim) as u32).collect();
        nonzero.iter().for_each(|&i| labels[i] = nonzero[0] as u32);
        labels
    })
}

/// Scales `row` to length 1. A row not longer than `min_length` becomes zero.
fn normalize(row: &mut [f32], min_length: f64) -> bool {
    let length = row.iter().map(|x| (*x as f64).powi(2)).sum::<f64>().sqrt();
    if length <= min_length {
        row.fill(0.0);
        return false;
    }
    row.iter_mut().for_each(|x| *x = (*x as f64 / length) as f32);
    true
}

/// The strongest pairs of each row, the strongest first.
type Strongest = Vec<Vec<(f32, u32)>>;

/// Compares each pair once. A row keeps its `k` strongest pairs, and an edge
/// exists if one of the two rows kept it.
///
/// With more than one thread, the caller's thread works too, and only it calls
/// `on_block`. If `on_block` panics, the other threads stop.
pub fn neighbors(
    vectors: &[f32],
    dim: usize,
    threshold: f32,
    k: usize,
    similarity_of: impl Fn(&[f32], &[f32]) -> f32 + Sync,
    threads: usize,
    mut on_block: impl FnMut(),
) -> Graph {
    let n = vectors.len() / dim;
    let row = |i: usize| &vectors[i * dim..(i + 1) * dim];
    // Each thread takes the next block of rows until none is left.
    let next = AtomicUsize::new(0);
    let stop = AtomicBool::new(false);
    let compare = |on_block: &mut dyn FnMut()| {
        let mut strongest: Strongest = vec![Vec::new(); n];
        loop {
            let block_p = next.fetch_add(1, Ordering::Relaxed) * BLOCK_ROWS;
            if block_p >= n {
                return strongest;
            }
            // Blocks keep both sides of a comparison in the CPU cache.
            for block_q in (block_p..n).step_by(BLOCK_ROWS) {
                if stop.load(Ordering::Relaxed) {
                    return strongest;
                }
                on_block();
                for p in block_p..(block_p + BLOCK_ROWS).min(n) {
                    for q in block_q.max(p + 1)..(block_q + BLOCK_ROWS).min(n) {
                        let similarity = similarity_of(row(p), row(q));
                        if similarity >= threshold {
                            keep(&mut strongest[p], k, similarity, q as u32);
                            keep(&mut strongest[q], k, similarity, p as u32);
                        }
                    }
                }
            }
        }
    };
    let strongest = std::thread::scope(|scope| {
        let workers: Vec<_> = with_signals_blocked(|| {
            (1..threads).map(|_| scope.spawn(|| compare(&mut || {}))).collect()
        });
        let guard = StopOnPanic(&stop);
        let mut strongest = compare(&mut on_block);
        for worker in workers {
            // The strongest pairs of the union do not depend on the sequence.
            let part = worker.join().expect("a majorclust thread failed");
            for (list, part) in strongest.iter_mut().zip(part) {
                part.into_iter().for_each(|(similarity, q)| keep(list, k, similarity, q));
            }
        }
        std::mem::forget(guard);
        strongest
    });
    let mut graph: Graph = vec![Vec::new(); n];
    for (p, list) in strongest.iter().enumerate() {
        for &(similarity, q) in list {
            let weight = ((similarity as f64).min(MAX_SIMILARITY) * WEIGHT_SCALE).round() as i64;
            graph[p].push((q, weight));
            graph[q as usize].push((p as u32, weight));
        }
    }
    for list in &mut graph {
        list.sort_unstable();
        list.dedup();
    }
    graph
}

/// Tells the other threads to stop when the caller's thread leaves with a panic.
struct StopOnPanic<'a>(&'a AtomicBool);

impl Drop for StopOnPanic<'_> {
    fn drop(&mut self) {
        self.0.store(true, Ordering::Relaxed);
    }
}

/// Runs `spawn` with all signals blocked. New threads keep this mask, so signals
/// go to the caller's thread only. PostgreSQL requires this.
#[cfg(unix)]
fn with_signals_blocked<T>(spawn: impl FnOnce() -> T) -> T {
    /// Large enough for `sigset_t` on Linux and macOS.
    #[repr(C, align(8))]
    struct SignalSet([u8; 128]);
    unsafe extern "C" {
        fn sigfillset(set: *mut SignalSet) -> i32;
        fn pthread_sigmask(how: i32, set: *const SignalSet, old: *mut SignalSet) -> i32;
    }
    const SIG_BLOCK: i32 = if cfg!(target_os = "linux") { 0 } else { 1 };
    const SIG_SETMASK: i32 = if cfg!(target_os = "linux") { 2 } else { 3 };
    let (mut all, mut old) = (SignalSet([0; 128]), SignalSet([0; 128]));
    // SAFETY: both sets are large enough and live during the calls.
    unsafe {
        sigfillset(&mut all);
        pthread_sigmask(SIG_BLOCK, &all, &mut old);
    }
    let result = spawn();
    // SAFETY: `old` is the mask from before.
    unsafe { pthread_sigmask(SIG_SETMASK, &old, std::ptr::null_mut()) };
    result
}

#[cfg(not(unix))]
fn with_signals_blocked<T>(spawn: impl FnOnce() -> T) -> T {
    spawn()
}

/// Inserts into a list with the strongest pair first and at most `k` entries.
/// If two similarities are equal, the lower row number comes first.
fn keep(list: &mut Vec<(f32, u32)>, k: usize, similarity: f32, row: u32) {
    let at = list.partition_point(|&(s, r)| s > similarity || (s == similarity && r < row));
    if at < k {
        list.truncate(k - 1);
        list.insert(at, (similarity, row));
    }
}

fn dot(a: &[f32], b: &[f32]) -> f32 {
    #[cfg(target_arch = "x86_64")]
    if is_x86_feature_detected!("avx2") {
        // SAFETY: the CPU supports AVX2.
        return unsafe { dot_avx2(a, b) };
    }
    dot_portable(a, b)
}

/// The same code as `dot_portable`, but the compiler can use AVX2.
#[cfg(target_arch = "x86_64")]
#[target_feature(enable = "avx2")]
fn dot_avx2(a: &[f32], b: &[f32]) -> f32 {
    dot_portable(a, b)
}

#[inline(always)]
fn dot_portable(a: &[f32], b: &[f32]) -> f32 {
    sum_in_lanes(a, b, |a, b| a * b)
}

/// The sum of `term` over all dimensions. The compiler can calculate the lanes in parallel.
#[inline(always)]
fn sum_in_lanes(a: &[f32], b: &[f32], term: impl Fn(f32, f32) -> f32) -> f32 {
    const LANES: usize = 32;
    let (a, a_rest) = a.as_chunks::<LANES>();
    let (b, b_rest) = b.as_chunks::<LANES>();
    let mut sums = [0f32; LANES];
    for (a, b) in a.iter().zip(b) {
        for i in 0..LANES {
            sums[i] += term(a[i], b[i]);
        }
    }
    let rest: f32 = a_rest.iter().zip(b_rest).map(|(&a, &b)| term(a, b)).sum();
    sums.iter().sum::<f32>() + rest
}

fn euclidean(a: &[f32], b: &[f32]) -> f32 {
    1.0 / (1.0 + sum_in_lanes(a, b, |a, b| (a - b) * (a - b)).sqrt())
}

fn manhattan(a: &[f32], b: &[f32]) -> f32 {
    1.0 / (1.0 + sum_in_lanes(a, b, |a, b| (a - b).abs()))
}

/// Runs `relabel` with `restarts` visit orders and keeps the densest result.
/// In a tie the earlier order wins, so one restart is the first of many.
fn best_labels(graph: &Graph, restarts: usize, mut on_block: impl FnMut()) -> Vec<u32> {
    let mut best = relabel(graph, &visit_order(graph.len(), 0));
    if restarts > 1 {
        let mut density = expected_density(graph, &best);
        for seed in 1..restarts {
            on_block();
            let labels = relabel(graph, &visit_order(graph.len(), seed as u64));
            let d = expected_density(graph, &labels);
            if d > density {
                (best, density) = (labels, d);
            }
        }
    }
    best
}

/// Expected density (Stein, Meyer zu Eissen and Wissbrock 2003), without the node counts: the sum over the clusters of
/// `size / n * weight inside / size^theta`, with `n^theta` = weight of the graph.
/// Unlike the weight inside the clusters, it is not highest for one large cluster.
fn expected_density(graph: &Graph, labels: &[u32]) -> f64 {
    let n = graph.len();
    let mut size = vec![0u32; n];
    let mut inside = vec![0i64; n];
    let mut total = 0i64;
    for (edges, &label) in graph.iter().zip(labels) {
        size[label as usize] += 1;
        for &(p, weight) in edges {
            total += weight;
            if labels[p as usize] == label {
                inside[label as usize] += weight;
            }
        }
    }
    // Each edge is in two lists.
    let total = total as f64 / (2.0 * WEIGHT_SCALE);
    if n < 2 || total <= 1.0 {
        return 0.0;
    }
    let theta = total.ln() / (n as f64).ln();
    size.iter()
        .zip(&inside)
        .filter(|&(&size, _)| size > 0)
        .map(|(&size, &weight)| {
            let size = size as f64;
            size / n as f64 * (weight as f64 / (2.0 * WEIGHT_SCALE)) / size.powf(theta)
        })
        .sum()
}

/// A fixed pseudo-random order (Fisher-Yates shuffle with SplitMix64).
/// Each `seed` gives another order.
pub fn visit_order(n: usize, seed: u64) -> Vec<u32> {
    let mut state = seed.wrapping_mul(0xd1b54a32d192ed03);
    let mut order: Vec<u32> = (0..n as u32).collect();
    for i in (1..n).rev() {
        state = state.wrapping_add(0x9e3779b97f4a7c15);
        let mut z = state;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d049bb133111eb);
        z ^= z >> 31;
        order.swap(i, (z % (i as u64 + 1)) as usize);
    }
    order
}

/// Gives each row the label with the highest attraction until no label changes.
/// In a tie the current label stays. If it is not in the tie, the lowest label wins.
pub fn relabel(graph: &Graph, order: &[u32]) -> Vec<u32> {
    let mut labels: Vec<u32> = (0..graph.len() as u32).collect();
    let mut attraction = vec![0i64; graph.len()];
    for _ in 0..MAX_PASSES {
        let mut ready = true;
        for &q in order {
            let edges = &graph[q as usize];
            for &(p, weight) in edges {
                attraction[labels[p as usize] as usize] += weight;
            }
            let current = labels[q as usize];
            let mut best = current;
            for &(p, _) in edges {
                let label = labels[p as usize];
                let (new, old) = (attraction[label as usize], attraction[best as usize]);
                if new > old || (new == old && best != current && label < best) {
                    best = label;
                }
            }
            for &(p, _) in edges {
                attraction[labels[p as usize] as usize] = 0;
            }
            if best != current {
                labels[q as usize] = best;
                ready = false;
            }
        }
        if ready {
            break;
        }
    }
    labels
}

/// Numbers the clusters by size and calculates the statistics of each row.
fn summarize(graph: &Graph, labels: &[u32]) -> Vec<Row> {
    let n = labels.len();
    let mut size = vec![0i32; n];
    let mut first_row = vec![n; n];
    for (i, &label) in labels.iter().enumerate() {
        size[label as usize] += 1;
        first_row[label as usize] = first_row[label as usize].min(i);
    }
    let mut by_size: Vec<usize> = (0..n).filter(|&label| size[label] > 0).collect();
    by_size.sort_by_key(|&label| (-size[label], first_row[label]));
    let mut id = vec![0i32; n];
    for (i, &label) in by_size.iter().enumerate() {
        id[label] = i as i32 + 1;
    }

    let mut attraction = vec![0i64; n + 1]; // indexed by cluster ID
    let mut rows = Vec::with_capacity(n);
    for (edges, &label) in graph.iter().zip(labels) {
        let own = id[label as usize];
        let ids = edges.iter().map(|&(p, _)| id[labels[p as usize] as usize]);
        for (id, &(_, weight)) in ids.clone().zip(edges) {
            attraction[id as usize] += weight;
        }
        let total: i64 = edges.iter().map(|&(_, weight)| weight).sum();
        let own_attraction = attraction[own as usize];
        let next = ids
            .clone()
            .filter(|&id| id != own)
            .max_by_key(|&id| (attraction[id as usize], -id))
            .map(|id| (id, attraction[id as usize] as f64 / WEIGHT_SCALE));
        ids.for_each(|id| attraction[id as usize] = 0);
        rows.push(Row {
            cluster_id: own,
            cluster_size: size[label as usize],
            degree: edges.len() as i32,
            attraction: own_attraction as f64 / WEIGHT_SCALE,
            share: (total > 0).then(|| own_attraction as f64 / total as f64),
            next,
        });
    }
    rows
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(vectors: Vec<f32>, dim: usize) -> Vec<Row> {
        cluster(vectors, dim, DEFAULTS, || {})
    }

    const DEFAULTS: Options = Options {
        similarity: Similarity::Cosine,
        centering: 1.0,
        threshold: 0.18,
        max_neighbors: 30,
        restarts: 1,
        threads: 1,
    };

    fn run_with(vectors: &[f32], dim: usize, options: Options) -> Vec<i32> {
        ids(&cluster(vectors.to_vec(), dim, options, || {}))
    }

    fn ids(rows: &[Row]) -> Vec<i32> {
        rows.iter().map(|r| r.cluster_id).collect()
    }

    /// `n` rows around each axis, with a small deterministic deviation.
    fn groups(axes: usize, n: usize, dim: usize) -> Vec<f32> {
        let mut vectors = Vec::new();
        for axis in 0..axes {
            for i in 0..n {
                for d in 0..dim {
                    let deviation = ((axis * n + i) * 31 + d * 17) % 13;
                    vectors.push(if d == axis { 1.0 } else { deviation as f32 * 0.005 });
                }
            }
        }
        vectors
    }

    #[test]
    fn separate_groups_give_separate_clusters() {
        for axes in [2, 3, 5] {
            let rows = run(groups(axes, 40, 40), 40);
            let expected: Vec<i32> = (0..axes as i32).flat_map(|c| vec![c + 1; 40]).collect();
            assert_eq!(ids(&rows), expected);
            assert!(rows.iter().all(|r| r.cluster_size == 40));
        }
    }

    #[test]
    fn largest_cluster_is_number_one() {
        let mut vectors = groups(2, 40, 8);
        vectors.drain(..20 * 8);
        let rows = run(vectors, 8);
        assert_eq!((rows[0].cluster_id, rows[0].cluster_size), (2, 20));
        assert_eq!((rows[59].cluster_id, rows[59].cluster_size), (1, 40));
    }

    #[test]
    fn small_and_degenerate_input() {
        assert!(run(vec![], 4).is_empty());
        assert_eq!(ids(&run(vec![1.0, 2.0], 2)), [1]);
        // Two different rows are opposite after centring.
        assert_eq!(ids(&run(vec![1.0, 2.0, 1.0, 2.1], 2)), [1, 2]);
        assert_eq!(ids(&run(vec![0.0; 6], 2)), [1, 2, 3]);
    }

    #[test]
    fn identical_rows_are_one_cluster_and_a_zero_row_is_not_in_it() {
        let v = [0.3f32, -0.7, 0.11];
        let vectors = [v, v, [0.0; 3], v.map(|x| x * 5.0)].concat();
        let rows = run(vectors, 3);
        assert_eq!(ids(&rows), [1, 1, 2, 1]);
        assert_eq!(rows[0].cluster_size, 3);
    }

    #[test]
    fn row_without_edges_has_no_share() {
        let mut vectors = groups(2, 10, 8);
        vectors.extend([0.0; 8]);
        let row = run(vectors, 8)[20];
        let expected = Row {
            cluster_id: 3,
            cluster_size: 1,
            degree: 0,
            attraction: 0.0,
            share: None,
            next: None,
        };
        assert_eq!(row, expected);
    }

    #[test]
    fn statistics_match_a_graph_calculated_by_hand() {
        // Rows 0, 1 and 2 are a triangle. Rows 3 and 4 are a pair. 2-3 is a bridge.
        let w = |x: f64| (x * WEIGHT_SCALE) as i64;
        let mut graph: Graph = vec![Vec::new(); 5];
        for (p, q, x) in [(0, 1, 0.5), (0, 2, 0.5), (1, 2, 0.5), (3, 4, 0.75), (2, 3, 0.25)] {
            graph[p].push((q as u32, w(x)));
            graph[q].push((p as u32, w(x)));
        }
        let labels = relabel(&graph, &[0, 1, 2, 3, 4]);
        let rows = summarize(&graph, &labels);
        assert_eq!(ids(&rows), [1, 1, 1, 2, 2]);
        assert_eq!((rows[2].degree, rows[2].attraction), (3, 1.0));
        assert_eq!((rows[2].share, rows[2].next), (Some(0.8), Some((2, 0.25))));
        assert_eq!((rows[3].share, rows[3].next), (Some(0.75), Some((1, 0.25))));
        assert_eq!((rows[4].share, rows[4].next), (Some(1.0), None));
    }

    #[test]
    fn neighbors_match_a_direct_search() {
        // 70 rows use more than two blocks. Many similarities are equal.
        let mut vectors: Vec<f32> =
            (0..70 * 5).map(|i| ((i * i * 7 + i) % 11) as f32 - 5.0).collect();
        prepare(&mut vectors, 5, DEFAULTS);
        let row = |i: usize| &vectors[i * 5..(i + 1) * 5];
        let kept: Vec<Vec<usize>> = (0..70)
            .map(|p| {
                let mut all: Vec<usize> =
                    (0..70).filter(|&q| q != p && dot(row(p), row(q)) >= 0.2).collect();
                all.sort_by(|&a, &b| dot(row(p), row(b)).total_cmp(&dot(row(p), row(a))));
                all.truncate(4);
                all
            })
            .collect();
        let graph = neighbors(&vectors, 5, 0.2, 4, dot, 1, || {});
        for p in 0..70 {
            let found: Vec<usize> = graph[p].iter().map(|e| e.0 as usize).collect();
            let expected: Vec<usize> =
                (0..70).filter(|&q| kept[p].contains(&q) || kept[q].contains(&p)).collect();
            assert_eq!(found, expected, "row {p}");
        }
    }

    #[test]
    fn expected_density_prefers_the_groups() {
        // Two complete groups of 6 rows with one weak bridge.
        let w = |x: f64| (x * WEIGHT_SCALE) as i64;
        let mut graph: Graph = vec![Vec::new(); 12];
        let mut pairs: Vec<(usize, usize, f64)> = (0..12)
            .flat_map(|p| (p + 1..12).map(move |q| (p, q, 0.9)))
            .filter(|&(p, q, _)| (p < 6) == (q < 6))
            .collect();
        pairs.push((5, 6, 0.1));
        for (p, q, x) in pairs {
            graph[p].push((q as u32, w(x)));
            graph[q].push((p as u32, w(x)));
        }
        let groups = expected_density(&graph, &[0, 0, 0, 0, 0, 0, 6, 6, 6, 6, 6, 6]);
        assert!(groups > expected_density(&graph, &[0; 12]));
        assert!(groups > expected_density(&graph, &(0..12).collect::<Vec<_>>()));
    }

    #[test]
    fn restarts_never_lower_the_density() {
        let mut vectors: Vec<f32> =
            (0..200 * 6).map(|i| ((i * i * 7 + i * 3) % 17) as f32 - 8.0).collect();
        prepare(&mut vectors, 6, DEFAULTS);
        let graph = neighbors(&vectors, 6, 0.18, 8, dot, 1, || {});
        let one = expected_density(&graph, &best_labels(&graph, 1, || {}));
        let many = best_labels(&graph, 20, || {});
        assert!(expected_density(&graph, &many) >= one);
        assert_eq!(many, best_labels(&graph, 20, || {}));
        assert_ne!(visit_order(200, 0), visit_order(200, 1));
    }

    #[test]
    fn centring_can_be_switched_off() {
        // The two groups share a large component, so raw cosine joins them.
        let vectors: Vec<f32> =
            groups(2, 10, 3).chunks(3).flat_map(|r| [r[0], r[1], 3.0]).collect();
        let centred = run_with(&vectors, 3, DEFAULTS);
        assert_eq!(centred, [vec![1; 10], vec![2; 10]].concat());
        let raw = run_with(&vectors, 3, Options { centering: 0.0, ..DEFAULTS });
        assert_eq!(raw, [1; 20]);
    }

    #[test]
    fn centring_can_be_partial() {
        // As above. A small part of the mean is not enough to separate the groups.
        let vectors: Vec<f32> =
            groups(2, 10, 3).chunks(3).flat_map(|r| [r[0], r[1], 3.0]).collect();
        let half = run_with(&vectors, 3, Options { centering: 0.1, ..DEFAULTS });
        assert_eq!(half, [1; 20]);
        let most = run_with(&vectors, 3, Options { centering: 0.99, ..DEFAULTS });
        assert_eq!(most, [vec![1; 10], vec![2; 10]].concat());
    }

    #[test]
    fn each_similarity_separates_two_groups() {
        let vectors = groups(2, 20, 8);
        let expected = [vec![1; 20], vec![2; 20]].concat();
        // The distances inside a group are near 0, between the groups near 1.4 and 2.
        for (similarity, threshold) in [
            (Similarity::Cosine, 0.18),
            (Similarity::Dot, 0.18),
            (Similarity::Euclidean, 0.6),
            (Similarity::Manhattan, 0.45),
        ] {
            let options = Options { similarity, threshold, ..DEFAULTS };
            assert_eq!(run_with(&vectors, 8, options), expected, "{similarity:?}");
        }
    }

    #[test]
    fn dot_uses_the_length_and_cosine_does_not() {
        // Two directions. The second row of each direction is short.
        let vectors = [2.0, 0.0, 0.1, 0.0, 0.0, 2.0, 0.0, 0.1];
        let options = Options { centering: 0.0, threshold: 0.5, ..DEFAULTS };
        assert_eq!(run_with(&vectors, 2, options), [1, 1, 2, 2]);
        let options = Options { similarity: Similarity::Dot, ..options };
        assert_eq!(run_with(&vectors, 2, options), [1, 2, 3, 4]);
    }

    #[test]
    fn huge_similarities_do_not_overflow() {
        let options = Options { similarity: Similarity::Dot, centering: 0.0, ..DEFAULTS };
        let rows = cluster(vec![1e30; 100], 1, options, || {});
        assert!(rows.iter().all(|r| r.cluster_size == 100 && r.attraction > 0.0));
    }

    #[test]
    fn distances_use_all_dimensions() {
        for n in [1, 31, 32, 33, 100] {
            let (a, b) = (vec![0.0; n], vec![1.0; n]);
            assert_eq!(euclidean(&a, &b), 1.0 / (1.0 + (n as f32).sqrt()));
            assert_eq!(manhattan(&a, &b), 1.0 / (1.0 + n as f32));
        }
    }

    #[test]
    fn threads_do_not_change_the_graph() {
        // Many similarities are equal, so the tie rule matters.
        let mut vectors: Vec<f32> =
            (0..1500 * 5).map(|i| ((i * i * 7 + i) % 11) as f32 - 5.0).collect();
        prepare(&mut vectors, 5, DEFAULTS);
        let one = neighbors(&vectors, 5, 0.2, 7, dot, 1, || {});
        for threads in [2, 3, 8] {
            assert!(neighbors(&vectors, 5, 0.2, 7, dot, threads, || {}) == one, "{threads}");
        }
    }

    #[test]
    #[should_panic(expected = "cancelled")]
    fn a_cancel_stops_all_threads() {
        neighbors(&vec![1.0; 4000], 1, 0.5, 3, dot, 4, || panic!("cancelled"));
    }

    #[test]
    fn dot_uses_all_dimensions() {
        for n in [1, 31, 32, 33, 100] {
            let a: Vec<f32> = (0..n).map(|i| i as f32).collect();
            assert_eq!(dot(&a, &a), (0..n).map(|i| (i * i) as f32).sum::<f32>());
        }
    }
}
