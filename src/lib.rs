use std::ffi::{CStr, CString, c_int, c_void};
use std::mem::size_of;
use std::ptr::null_mut;

use pgrx::guc::{GucContext, GucFlags, GucRegistry, GucSetting};
use pgrx::pg_sys::ffi::pg_guard_ffi_boundary;
use pgrx::pg_sys::panic::ErrorReport;
use pgrx::pg_sys::{Datum, FunctionCallInfo, Pg_finfo_record};
use pgrx::prelude::*;

mod cluster;
use cluster::{Options, Row, Similarity};

pgrx::pg_module_magic!();

static MAX_ROWS: GucSetting<i32> = GucSetting::<i32>::new(10_000);
static THREADS: GucSetting<i32> = GucSetting::<i32>::new(4);
// Each of these applies when a call leaves out the parameter of the same name.
static SIMILARITY: GucSetting<Option<CString>> =
    GucSetting::<Option<CString>>::new(Some(c"cosine"));
/// 0 means the default of the similarity.
static THRESHOLD: GucSetting<f64> = GucSetting::<f64>::new(0.0);
static MAX_NEIGHBORS: GucSetting<i32> = GucSetting::<i32>::new(30);
static CENTERING: GucSetting<f64> = GucSetting::<f64>::new(1.0);
/// 0 means all dimensions.
static DIMENSIONS: GucSetting<i32> = GucSetting::<i32>::new(0);
static RESTARTS: GucSetting<i32> = GucSetting::<i32>::new(1);

#[pg_guard]
pub extern "C-unwind" fn _PG_init() {
    GucRegistry::define_int_guc(
        c"majorclust.max_rows",
        c"Maximum number of rows in one majorclust() window partition.",
        c"The run time increases with the square of the number of rows.",
        &MAX_ROWS,
        1,
        100_000,
        GucContext::Userset,
        GucFlags::default(),
    );
    GucRegistry::define_int_guc(
        c"majorclust.threads",
        c"Threads for one majorclust() call with 1000 rows or more.",
        c"Not more than the number of CPUs are used. The result does not depend on it.",
        &THREADS,
        1,
        64,
        GucContext::Userset,
        GucFlags::default(),
    );
    GucRegistry::define_string_guc(
        c"majorclust.similarity",
        c"Default of the parameter similarity: cosine, dot, euclidean or manhattan.",
        c"",
        &SIMILARITY,
        GucContext::Userset,
        GucFlags::default(),
    );
    define_float(
        c"majorclust.threshold",
        c"Default of the parameter threshold. 0 means 0.18, for cosine only.",
        &THRESHOLD,
        1e9,
    );
    define_int(
        c"majorclust.max_neighbors",
        c"Default of the parameter max_neighbors.",
        &MAX_NEIGHBORS,
        1,
        1000,
    );
    define_float(c"majorclust.centering", c"Default of the parameter centering.", &CENTERING, 1.0);
    define_int(
        c"majorclust.dimensions",
        c"Default of the parameter dimensions. 0 means all.",
        &DIMENSIONS,
        0,
        16_000,
    );
    define_int(c"majorclust.restarts", c"Default of the parameter restarts.", &RESTARTS, 1, 100);
}

/// A user setting from `min` to `max`.
fn define_int(
    name: &'static CStr,
    description: &'static CStr,
    setting: &'static GucSetting<i32>,
    min: i32,
    max: i32,
) {
    let (context, flags) = (GucContext::Userset, GucFlags::default());
    GucRegistry::define_int_guc(name, description, c"", setting, min, max, context, flags);
}

/// A user setting from 0 to `max`.
fn define_float(
    name: &'static CStr,
    description: &'static CStr,
    setting: &'static GucSetting<f64>,
    max: f64,
) {
    let (context, flags) = (GucContext::Userset, GucFlags::default());
    GucRegistry::define_float_guc(name, description, c"", setting, 0.0, max, context, flags);
}

extension_sql!(
    r#"
CREATE TYPE majorclust_result AS (
    cluster_id       int,
    cluster_size     int,
    degree           int,
    attraction       float8,
    share            float8,
    next_cluster_id  int,
    next_attraction  float8
);

-- A NULL parameter takes the setting majorclust.<name>. Settings make the function STABLE.
CREATE FUNCTION majorclust(
    embedding      vector,
    threshold      float8 DEFAULT NULL,
    max_neighbors  int DEFAULT NULL,
    similarity     text DEFAULT NULL,
    centering      float8 DEFAULT NULL,
    dimensions     int DEFAULT NULL,
    restarts       int DEFAULT NULL
) RETURNS majorclust_result
WINDOW STABLE PARALLEL SAFE
LANGUAGE c AS 'MODULE_PATHNAME', 'majorclust';

COMMENT ON FUNCTION majorclust(vector, float8, int, text, float8, int, int) IS
    'MajorClust cluster and similarity statistics of each row in the window partition';
"#,
    name = "majorclust"
);

// pgrx has no bindings for windowapi.h.
type WindowObject = *mut c_void;
const WINDOW_SEEK_HEAD: c_int = 1;

unsafe extern "C-unwind" {
    fn WinGetPartitionLocalMemory(winobj: WindowObject, size: usize) -> *mut c_void;
    fn WinGetPartitionRowCount(winobj: WindowObject) -> i64;
    fn WinGetCurrentPosition(winobj: WindowObject) -> i64;
    fn WinGetFuncArgCurrent(winobj: WindowObject, argno: c_int, isnull: *mut bool) -> Datum;
    fn WinGetFuncArgInPartition(
        winobj: WindowObject,
        argno: c_int,
        relpos: c_int,
        seektype: c_int,
        set_mark: bool,
        isnull: *mut bool,
        isout: *mut bool,
    ) -> Datum;
    #[cfg(feature = "pg19")]
    fn WinCheckAndInitializeNullTreatment(
        winobj: WindowObject,
        allow_null_treatment: bool,
        fcinfo: FunctionCallInfo,
    );
}

/// The start of the partition memory. One `Option<Row>` for each row follows it.
/// PostgreSQL gives zeroed memory and frees it without running destructors.
#[repr(C, align(8))]
struct PartitionHeader {
    ready: bool,
}

#[unsafe(no_mangle)]
pub extern "C" fn pg_finfo_majorclust() -> &'static Pg_finfo_record {
    const V1: Pg_finfo_record = Pg_finfo_record { api_version: 1 };
    &V1
}

/// # Safety
/// PostgreSQL must call this as the window function that the SQL above declares.
#[unsafe(no_mangle)]
#[pg_guard]
pub unsafe extern "C-unwind" fn majorclust(fcinfo: FunctionCallInfo) -> Datum {
    // SAFETY: the parser permits a window function only with an OVER clause, so
    // `context` is a WindowObject. The memory has space for the header and all
    // rows, and `ready` is set only after all rows are written.
    unsafe {
        let winobj: WindowObject = (*fcinfo).context.cast();
        // The library of this version must not run below the SQL of an older version.
        if (*fcinfo).nargs != 7 {
            invalid(
                "majorclust: the function in this database is from another version of the extension. Run DROP EXTENSION pg_major_clust, then CREATE EXTENSION pg_major_clust.",
            );
        }
        // PostgreSQL 19 accepts IGNORE NULLS for each window function that does not refuse it.
        #[cfg(feature = "pg19")]
        pg_guard_ffi_boundary(|| WinCheckAndInitializeNullTreatment(winobj, false, fcinfo));
        let count = pg_guard_ffi_boundary(|| WinGetPartitionRowCount(winobj));
        let max_rows = MAX_ROWS.get();
        if count > max_rows as i64 {
            ErrorReport::new(
                PgSqlErrorCode::ERRCODE_PROGRAM_LIMIT_EXCEEDED,
                format!(
                    "majorclust: the partition has {count} rows, but majorclust.max_rows is {max_rows}"
                ),
                function_name!(),
            )
            .set_hint("Put LIMIT or WHERE in a subquery below majorclust(), or increase majorclust.max_rows.")
            .report(PgLogLevel::ERROR);
        }
        let size = size_of::<PartitionHeader>() + count as usize * size_of::<Option<Row>>();
        let header: *mut PartitionHeader =
            pg_guard_ffi_boundary(|| WinGetPartitionLocalMemory(winobj, size)).cast();
        let results: *mut Option<Row> = header.add(1).cast();
        if !(*header).ready {
            for (i, result) in cluster_partition(winobj, count as usize).into_iter().enumerate() {
                results.add(i).write(result);
            }
            (*header).ready = true;
        }
        let position = pg_guard_ffi_boundary(|| WinGetCurrentPosition(winobj));
        match *results.add(position as usize) {
            Some(row) => composite(fcinfo, row),
            None => {
                (*fcinfo).isnull = true;
                Datum::null()
            }
        }
    }
}

/// Clusters all rows of the partition. A NULL embedding gives `None`.
///
/// # Safety
/// `winobj` must be the window object of the current `majorclust` call.
unsafe fn cluster_partition(winobj: WindowObject, count: usize) -> Vec<Option<Row>> {
    // SAFETY: `winobj` is the window object of this call.
    let (options, dimensions) = unsafe { read_options(winobj) };

    let mut vectors = Vec::new();
    // `full_dim` is the size of the input vectors, `dim` the size of the part in use.
    let (mut full_dim, mut dim) = (0, 0);
    let mut has_vector = vec![false; count];
    for (i, has_vector) in has_vector.iter_mut().enumerate() {
        pgrx::check_for_interrupts();
        let (mut isnull, mut isout) = (false, false);
        // SAFETY: `i` is a row of the partition and argument 0 is a pgvector `vector`.
        unsafe {
            let datum = pg_guard_ffi_boundary(|| {
                WinGetFuncArgInPartition(
                    winobj,
                    0,
                    i as c_int,
                    WINDOW_SEEK_HEAD,
                    false,
                    &mut isnull,
                    &mut isout,
                )
            });
            if isnull {
                continue;
            }
            let start = vectors.len();
            let row_dim = append_vector(datum, &mut vectors);
            if full_dim == 0 {
                full_dim = row_dim;
                dim = dimensions.unwrap_or(row_dim);
                if dim > row_dim {
                    invalid(format!(
                        "majorclust: dimensions is {dim}, but the vectors have {row_dim}"
                    ));
                }
                // Room for the last row before it is shortened.
                vectors.reserve((count - i - 1) * dim + full_dim - dim);
            } else if full_dim != row_dim {
                invalid(format!(
                    "majorclust: different vector dimensions {full_dim} and {row_dim}"
                ));
            }
            vectors.truncate(start + dim);
        }
        *has_vector = true;
    }
    if dim == 0 {
        return vec![None; count];
    }
    let mut rows = cluster::cluster(vectors, dim, options, pgrx::check_for_interrupts).into_iter();
    has_vector.into_iter().map(|has| if has { rows.next() } else { None }).collect()
}

/// Reads and checks the arguments after the embedding, from the current row.
/// The second value is the number of dimensions to use, `None` for all.
///
/// # Safety
/// `winobj` must be the window object of the current `majorclust` call.
unsafe fn read_options(winobj: WindowObject) -> (Options, Option<usize>) {
    // SAFETY: the SQL declaration gives the types of arguments 1 to 6.
    let (threshold, max_neighbors, similarity, centering, dimensions, restarts) = unsafe {
        let [t, k, s, c, d, r] = [1, 2, 3, 4, 5, 6].map(|i| argument(winobj, i));
        (
            f64::from_datum(t.0, t.1),
            i32::from_datum(k.0, k.1),
            String::from_datum(s.0, s.1),
            f64::from_datum(c.0, c.1),
            i32::from_datum(d.0, d.1),
            i32::from_datum(r.0, r.1),
        )
    };
    let similarity =
        similarity.or_else(|| SIMILARITY.get().map(|name| name.to_string_lossy().into_owned()));
    let similarity = match similarity.as_deref() {
        Some("cosine") => Similarity::Cosine,
        Some("dot") => Similarity::Dot,
        Some("euclidean") => Similarity::Euclidean,
        Some("manhattan") => Similarity::Manhattan,
        _ => invalid("majorclust: similarity must be cosine, dot, euclidean or manhattan"),
    };
    let threshold = match threshold.or_else(|| Some(THRESHOLD.get()).filter(|&t| t > 0.0)) {
        Some(t) => t,
        None if similarity == Similarity::Cosine => 0.18,
        None => invalid("majorclust: set a threshold, only cosine has a default"),
    };
    // An inner product has no upper limit.
    let highest = if similarity == Similarity::Dot { f64::MAX } else { 1.0 };
    if !(threshold > 0.0 && threshold <= highest) {
        invalid("majorclust: threshold must be more than 0 and at most 1 (no upper limit for dot)");
    }
    let max_neighbors = Some(max_neighbors.unwrap_or_else(|| MAX_NEIGHBORS.get()))
        .filter(|k| (1..=1000).contains(k))
        .unwrap_or_else(|| invalid("majorclust: max_neighbors must be from 1 to 1000"));
    let centering = Some(centering.unwrap_or_else(|| CENTERING.get()))
        .filter(|c| (0.0..=1.0).contains(c))
        .unwrap_or_else(|| invalid("majorclust: centering must be from 0 to 1"));
    let dimensions = dimensions.or_else(|| Some(DIMENSIONS.get()).filter(|&d| d > 0)).map(|d| {
        usize::try_from(d)
            .ok()
            .filter(|&d| d > 0)
            .unwrap_or_else(|| invalid("majorclust: dimensions must be 1 or more"))
    });
    let restarts = Some(restarts.unwrap_or_else(|| RESTARTS.get()))
        .filter(|r| (1..=100).contains(r))
        .unwrap_or_else(|| invalid("majorclust: restarts must be from 1 to 100"));
    let options = Options {
        similarity,
        centering,
        threshold,
        max_neighbors: max_neighbors as usize,
        restarts: restarts as usize,
        threads: std::thread::available_parallelism()
            .map_or(1, |cpus| cpus.get().min(THREADS.get() as usize)),
    };
    (options, dimensions)
}

/// # Safety
/// `winobj` must be valid and `argno` must be an argument of the function.
unsafe fn argument(winobj: WindowObject, argno: c_int) -> (Datum, bool) {
    let mut isnull = false;
    // SAFETY: the caller guarantees `winobj` and `argno`.
    let datum =
        unsafe { pg_guard_ffi_boundary(|| WinGetFuncArgCurrent(winobj, argno, &mut isnull)) };
    (datum, isnull)
}

fn invalid(message: impl Into<String>) -> ! {
    ereport!(ERROR, PgSqlErrorCode::ERRCODE_INVALID_PARAMETER_VALUE, message.into());
}

/// Appends the values of a pgvector `vector` and returns its dimensions.
/// Layout: int32 varlena header, int16 dimensions, int16 unused, float4 values.
///
/// # Safety
/// `datum` must be a non-NULL `vector`.
unsafe fn append_vector(datum: Datum, vectors: &mut Vec<f32>) -> usize {
    const HEADER: usize = 8;
    let original: *mut pg_sys::varlena = datum.cast_mut_ptr();
    // SAFETY: a detoasted value is aligned and has a 4-byte header. The check of
    // the length makes sure that all values are inside the allocation.
    unsafe {
        let detoasted = pg_sys::pg_detoast_datum(original);
        let bytes: *const u8 = detoasted.cast_const().cast();
        let size = pg_sys::VARSIZE!(detoasted).get() as usize;
        let dim = if size > HEADER { bytes.add(4).cast::<i16>().read() as usize } else { 0 };
        if dim == 0 || size != HEADER + dim * size_of::<f32>() {
            ereport!(
                ERROR,
                PgSqlErrorCode::ERRCODE_DATA_CORRUPTED,
                "majorclust: unknown data layout of type vector"
            );
        }
        vectors.extend_from_slice(std::slice::from_raw_parts(bytes.add(HEADER).cast(), dim));
        if detoasted != original {
            pg_sys::pfree(detoasted.cast());
        }
        dim
    }
}

/// Makes a `majorclust_result` value.
///
/// # Safety
/// `fcinfo` must be the current call of `majorclust`.
unsafe fn composite(fcinfo: FunctionCallInfo, row: Row) -> Datum {
    let fields = [
        row.cluster_id.into_datum(),
        row.cluster_size.into_datum(),
        row.degree.into_datum(),
        row.attraction.into_datum(),
        row.share.into_datum(),
        row.next.map(|n| n.0).into_datum(),
        row.next.map(|n| n.1).into_datum(),
    ];
    let values = fields.map(|f| f.unwrap_or(Datum::null()));
    let nulls = fields.map(|f| f.is_none());
    // SAFETY: the SQL declaration returns a composite type with these seven fields.
    unsafe {
        let mut desc = null_mut();
        pg_sys::get_call_result_type(fcinfo, null_mut(), &mut desc);
        let tuple = pg_sys::heap_form_tuple(desc, values.as_ptr(), nulls.as_ptr());
        pg_sys::heap_copy_tuple_as_datum(tuple, desc)
    }
}
