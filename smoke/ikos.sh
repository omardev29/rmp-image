#!/bin/sh
# ikos.sh [-D FAR]: smoke/ikos.cpp through IKOS, as the framework's tools/prove_ikos.py runs it.
# "N safe" and 0, or what is wrong and 1.
set -eu
clang++-14 -S -emit-llvm -g -O0 -Xclang -disable-O0-optnone "$@" ikos.cpp -o ikos.ll
ikos-pp -opt=basic -entry-points=main ikos.ll -o ikos.bc
ikos-analyzer -a=boa,nullity,uva,sio,dca -d=apron-polka-polyhedra -entry-points=main \
    -narrowing-strategy=meet -narrowing-iterations=2 -allow-dbg-mismatch -display-checks=no \
    -display-inv=no -progress=no -log=error ikos.bc -o ikos.db
python3 -c '
import sqlite3, sys
rows = list(sqlite3.connect("ikos.db").execute(
    "select c.kind, c.status, s.line from checks c join statements s on s.id = c.statement_id"))
wrong = sorted({f"line {line}: an index past an end" if kind == 22 else f"line {line}: kind {kind}"
                for kind, status, line in rows if status != 0})
print("; ".join(wrong) if wrong else f"{len(rows)} safe")
sys.exit(bool(wrong or not rows))'
