# LLVM emission

[ir_abi.cl](ir_abi.cl) lowers calling conventions and validates physical graphs. [ir_emit.cl](ir_emit.cl) emits reachable functions through [ir_module.cl](ir_module.cl). [ir_glue.cl](ir_glue.cl) and [ir_cleanup.cl](ir_cleanup.cl) preserve destruction on normal and unwind paths. [ir_frames.cl](ir_frames.cl) and [ir_worker.cl](ir_worker.cl) implement the continuation ABI. The driver invokes Clang only after a complete module is available.

[All compiler phases](../README.md)
