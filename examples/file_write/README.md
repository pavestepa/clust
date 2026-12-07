# Async file writing

Run `clust run main.cl` from this directory. The program creates or truncates
`output.txt` and copies the first block of `sample.txt`, retrying short writes
with `write_all_at`. A failed write is reported as a nonzero process exit code. This is
not a general file copy or a durability guarantee.
