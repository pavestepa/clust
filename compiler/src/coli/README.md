# Ownership and lifetime inference

[returns.cl](returns.cl) derives result origins and writes. [provenance.cl](provenance.cl) tracks borrowed places. [validation.cl](validation.cl) constructs `Checked`, verifies moves and loan conflicts, and checks initialization and cleanup before publishing a graph. [suspension.cl](suspension.cl) records which boundaries can suspend. PURO consumes these facts only after successful validation.

[All compiler phases](../README.md)
