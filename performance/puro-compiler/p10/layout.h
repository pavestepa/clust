#pragma once
#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef size_t U;
typedef uint8_t Byte;
typedef struct { void *p; U n, cap; } Vec;
typedef struct { const Byte *p; U tag; } Text;
typedef struct { U file, start, end; } Span;
typedef struct {
    Byte kind, flags;
    Span span;
    U slot, layout, declaration, parameter;
    __uint128_t bits;
    Text name, ty;
    Vec children;
    U mask;
} Node;
typedef struct {
    Byte kind;
    Span span;
    U next, other;
    Vec ends;
    Node target;
    Vec args;
    Byte op;
    U slot;
    Text name;
    U mask;
} Block;
typedef struct {
    U entry;
    Byte result_access;
    Text result;
    U layout;
    Vec blocks, locals, parents, construction, owners, fields, parameters;
    U current, first, scope;
    Vec scopes, loops;
    U mask;
} Graph;

_Static_assert(sizeof(U)==8 && sizeof(Vec)==24 && sizeof(Text)==16, "descriptor layout");
_Static_assert(sizeof(Node)==144 && offsetof(Node,bits)==64 && offsetof(Node,children)==112, "node layout");
_Static_assert(sizeof(Block)==288 && offsetof(Block,target)==80 && offsetof(Block,args)==224, "block layout");
_Static_assert(sizeof(Graph)==288 && offsetof(Graph,blocks)==40 && offsetof(Graph,loops)==256, "graph layout");
