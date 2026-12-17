; Nodes belong to their object payload. Only observed, still-live owners
; appear in the thread-local registry. A token never dereferences a stale node.
; Allocation kind uses a byte of header padding. Heap nodes start zeroed.
%weak.header = type { ptr, i64, i8, i8 }
@clust.weak.head = internal thread_local global ptr null
@clust.weak.generation = internal thread_local global i64 0

define internal { i64, i64 } @clust.weak.token(ptr %object) {
entry:
  %phasep = getelementptr %weak.header, ptr %object, i32 0, i32 2
  %phase = load i8, ptr %phasep
  %dead = icmp eq i8 %phase, 2
  br i1 %dead, label %expired, label %live
expired:
  ret { i64, i64 } zeroinitializer
live:
  %genp = getelementptr %weak.header, ptr %object, i32 0, i32 1
  %existing = load i64, ptr %genp
  %fresh = icmp eq i64 %existing, 0
  br i1 %fresh, label %register, label %done
register:
  %old = load i64, ptr @clust.weak.generation
  %generation = add i64 %old, 1
  %exhausted = icmp eq i64 %generation, 0
  br i1 %exhausted, label %abort, label %link
abort:
  call void @abort()
  unreachable
link:
  store i64 %generation, ptr @clust.weak.generation
  store i64 %generation, ptr %genp
  %head = load ptr, ptr @clust.weak.head
  store ptr %head, ptr %object
  store ptr %object, ptr @clust.weak.head
  br label %done
done:
  %gen = phi i64 [%existing, %live], [%generation, %link]
  %address = ptrtoint ptr %object to i64
  %a = insertvalue { i64, i64 } zeroinitializer, i64 %address, 0
  %token = insertvalue { i64, i64 } %a, i64 %gen, 1
  ret { i64, i64 } %token
}

define internal ptr @clust.weak.lookup({ i64, i64 } %token) {
entry:
  %addr = extractvalue { i64, i64 } %token, 0
  %gen = extractvalue { i64, i64 } %token, 1
  %target = inttoptr i64 %addr to ptr
  %head = load ptr, ptr @clust.weak.head
  ; The most recently registered live node is common for nested owners.
  ; Only load the generation through a checked registry pointer.
  %present = icmp ne ptr %head, null
  %same = icmp eq ptr %head, %target
  %hit = and i1 %present, %same
  br i1 %hit, label %front, label %scan
front:
  %frontp = getelementptr %weak.header, ptr %head, i32 0, i32 1
  %stamp = load i64, ptr %frontp
  %fresh = icmp eq i64 %stamp, %gen
  %found = select i1 %fresh, ptr %head, ptr null
  ret ptr %found
scan:
  %p = phi ptr [%head, %entry], [%next, %advance]
  %end = icmp eq ptr %p, null
  br i1 %end, label %missing, label %compare
compare:
  %match = icmp eq ptr %p, %target
  br i1 %match, label %check, label %advance
advance:
  %next = load ptr, ptr %p
  br label %scan
check:
  %genp = getelementptr %weak.header, ptr %p, i32 0, i32 1
  %current = load i64, ptr %genp
  %valid = icmp eq i64 %current, %gen
  %result = select i1 %valid, ptr %p, ptr null
  ret ptr %result
missing:
  ret ptr null
}

define internal void @clust.weak.unlink(ptr %target) {
entry:
  %genp = getelementptr %weak.header, ptr %target, i32 0, i32 1
  %gen = load i64, ptr %genp
  %registered = icmp ne i64 %gen, 0
  br i1 %registered, label %start, label %done
start:
  %head = load ptr, ptr @clust.weak.head
  %first = icmp eq ptr %head, %target
  br i1 %first, label %front, label %scan
front:
  %tail = load ptr, ptr %target
  store ptr %tail, ptr @clust.weak.head
  store i64 0, ptr %genp
  br label %done
scan:
  %link = phi ptr [%head, %start], [%p, %advance]
  %p = load ptr, ptr %link
  %match = icmp eq ptr %p, %target
  br i1 %match, label %remove, label %advance
advance:
  br label %scan
remove:
  %next = load ptr, ptr %p
  store ptr %next, ptr %link
  store i64 0, ptr %genp
  br label %done
done:
  ret void
}
