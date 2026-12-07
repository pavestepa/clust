# tokio_support

This document describes the Foundation 1.0 profile or its implementation. The [language transition](../../../docs/language-transition.md) governs new language, std and runtime work.

Spawn Send futures on the Tokio scheduler. A task handle aborts on drop. Channels have bounded capacity, actors drain their mailboxes in order and mutex updates hold the guard for one synchronous state transition.

Module entry: [tokio_support](../tokio_support.rs).
