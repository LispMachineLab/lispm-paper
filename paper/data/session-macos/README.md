# Formal macOS session discovery measurements

Five batches with eight terminal streams (12 paired runs each), followed by one
12-pair batch for each of the two no-stream configurations. The host was an Apple
M1 Max, arm64 macOS 27.0.1, Emacs 31.1, SBCL 2.6.9, running the verified signed
v0.10.1 source build. Check the revision and hash pins in the adjacent files.
Terminal batches use the native terminal module and the desktop frame clock;
no-terminal batches use direct timer dispatch, so this is not an isolation of
terminal load alone. Reproduce with `sh reproduce.sh`; see the top-level
README for the table command.

The operator reported a separate heavy workload during an earlier pilot
session. Neither the pilot nor the intermediate spot check enters this dataset.
No successful formal-session pair was discarded or winsorized. The artifact
reports the full 60-pair eight-stream distribution and batch summaries.
The aggregate host CPU log records user, system and idle percentages every
two seconds, including the benchmark's own work. It is not a thread trace
and does not establish the cause of any observed callback delay.

The logged metric is positive excess over the nominal 2 ms callback gap,
not keyboard or display latency. Cold and warm refer to application caches
and not the OS page cache. The harness checks 256 rows, cross-reader sorted-ID
agreement, and sidecar cold/warm cache hits. Logs are synthetic. The only
change to raw JSON is replacement of the temporary checkout pathname.
