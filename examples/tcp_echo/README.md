# Native TCP echo

Run `clust run main.cl` from this directory. The listener binds to loopback
with an ephemeral port. A child task owns the listener, accepts the connection,
and echoes two bytes sent separately. The client also uses the Clust standard library. The
expected exit code is zero. No external service or fixed port is required.
