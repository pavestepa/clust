# Parsing and diagnostics

[lexer.cl](lexer.cl) turns UTF-8 bytes into tokens with spans from [source.cl](source.cl). [cursor.cl](cursor.cl) provides lookahead and rollback. [modules.cl](modules.cl) parses declarations and imports. Expression, type, function and collection parsing share that cursor. Keep diagnostic locations in the original file and render them through [diagnostic.cl](diagnostic.cl).

[All compiler phases](../README.md)
