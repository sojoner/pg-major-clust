"""Independent check of the SQL function spread(). Reads "set<TAB>embedding" rows. Uses the standard library only."""
import itertools
import json
import math
import statistics
import sys


def unit(v):
    length = math.hypot(*v)
    return [x / length for x in v]


for name, group in itertools.groupby((line.split("\t") for line in sys.stdin), key=lambda row: row[0]):
    rows = [unit(json.loads(embedding)) for _, embedding in group]
    mean = [math.fsum(column) / len(rows) for column in zip(*rows)]
    rows = [unit([x - m for x, m in zip(row, mean)]) for row in rows]
    pairs = [math.sumprod(a, b) for a, b in itertools.combinations(rows, 2)]
    print(f"{name:18} python_spread {statistics.pstdev(pairs):.6f}")
