# Cargo application builds

This document describes the Foundation 1.0 profile or its implementation. The [language transition](../../../docs/language-transition.md) governs new language, std and runtime work.

The parent project module reads Clust.toml and resolves foreign library paths.
The build module creates a Cargo package under target/clust, passes the
selected profile and dependencies to Cargo, and returns the executable path
and checked source. The mixed source staging helper is retained for the historical runner only.

Native async applications embed the continuation runtime and platform driver dependencies. The historical runner alone emits Tokio projects. [Project entry](../project.rs).
