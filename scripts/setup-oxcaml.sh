#!/usr/bin/env bash
# Source patches that let the vendored tree compile with OxCaml as well as stock
# OCaml. Each one is plain OCaml that behaves identically on stock OCaml, so they
# are applied for every compiler. Called by setup-monorepo.sh ([35]-[45], [48]-[53], [55]-[62], [66], [69], [71], [73]) and, for
# infer's own checkouts that vendor-javalib-sawja.sh resets on every build, by
# vendor-javalib-sawja.sh ([46]-[47]). scripts/tests/oxcaml-repros.sh reproduces
# each class of incompatibility on its own.
#
# Usage: bash scripts/setup-oxcaml.sh            duniverse/ and vendor/
#        bash scripts/setup-oxcaml.sh post-expand after scripts/ppx-expand.sh
#        bash scripts/setup-oxcaml.sh infer <dir> extlib, javalib and sawja under <dir>
#
# Most entries eta-expand a stdlib function that OxCaml gives local (stack)
# parameters: re-exported curried (`let f = List.f`, `include List`, a record
# field, a partial application), its partial application is a local closure, so
# it no longer matches a signature that promises a global function.
set -euo pipefail
MONOREPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$MONOREPO_DIR"

# replace <num> <label> <file> <old> <new> [all]: exact replacement, idempotent
# (a no-op once applied). Without "all", <old> must occur
# exactly once; a source in any other shape is an error, not a silent skip.
replace() {
  # A file a later `variant` split: patch both of its copies.
  local d=${3%/*} ext=${3##*.} stem
  stem=$(basename "$3" ".$ext")
  if [ ! -e "$3" ] && [ -e "$d/$stem.upstream.$ext" ]; then
    replace "$1" "$2" "$d/$stem.upstream.$ext" "$4" "$5" "${6:-}"
    replace "$1" "$2" "$d/$stem.oxcaml.$ext" "$4" "$5" "${6:-}"
    return
  fi
  # An expanded file was patched before the expansion, which reprints it; the
  # manifest check covers its content.
  if [ -z "${POST_EXPAND:-}" ] && [ -f duniverse/.ppx-expanded ] && grep -q "  $3\$" duniverse/.ppx-expanded; then
    echo "  [$1] $2: already applied (ppx-expanded)."
    return
  fi
  OX_OLD="$4" OX_NEW="$5" OX_ALL="${6:-}" python3 - "$1" "$2" "$3" <<'PYEOF'
import os, sys
num, label, path = sys.argv[1:]
old, new, every = os.environ["OX_OLD"], os.environ["OX_NEW"], os.environ["OX_ALL"] == "all"
s = open(path).read()
n = s.count(old)
# Applied when <new> is there and <old> is either gone or part of <new> (an insertion).
if new in s and (n == 0 or old in new):
    print(f"  [{num}] {label}: already applied.")
    sys.exit(0)
if n == 0 or (n > 1 and not every):
    sys.exit(f"  [{num}] {label}: {path} not in the expected shape ({n} matches)")
open(path, "w").write(s.replace(old, new))
print(f"  [{num}] {label}: patched ({n}x).")
PYEOF
}

# after <num> <label> <file> <anchor> <text>: insert <text> right after the only
# occurrence of <anchor>; a no-op if it is already there.
after() {
  replace "$1" "$2" "$3" "$4" "$4$5"
}

# variant <num> <label> <file> <old> <new>: for code no one source of which
# compiles on both (compiler-libs' API, OxCaml-only syntax). Keeps <file>
# as <stem>.upstream.<ext>, writes <stem>.oxcaml.<ext> with <old> replaced by <new>,
# and adds the rule OxCaml's own vendored libraries use to pick one (it works
# from dune lang 1.0, which some of these projects declare).
variant() {
  local num=$1 label=$2 f=$3 d ext stem
  d=$(dirname "$f"); ext=${f##*.}; stem=$(basename "$f" ".$ext")
  if [ -f "$d/$stem.oxcaml.$ext" ]; then
    echo "  [$num] $label: already applied."
    return
  fi
  mv "$f" "$d/$stem.upstream.$ext"
  cp "$d/$stem.upstream.$ext" "$d/$stem.oxcaml.$ext"
  if [ "$4" = --any ]; then
    any_params "$num" "$label" "$d/$stem.oxcaml.$ext"
  else
    replace "$num" "$label" "$d/$stem.oxcaml.$ext" "$4" "$5"
  fi
  cat >> "$d/dune" <<EOF

(rule
 (targets $stem.$ext)
 (deps $stem.upstream.$ext $stem.oxcaml.$ext)
 (action
  (with-stdout-to
   %{targets}
   (system
    "case '%{ocaml_version}' in *+ox*) cat $stem.oxcaml.$ext ;; *) cat $stem.upstream.$ext ;; esac"))))
EOF
}

# any_params <num> <label> <file>: give every re-export of a type whose
# parameters OxCaml made `any` (result, Either.t, Seq.node, ref, list) the same
# parameters, so it may restate the constructors (and Seq.t, which node refers to). `variant <num> <label> <file>
# --any` applies it to the OxCaml copy only.
any_params() {
  python3 - "$@" <<'PYEOF'
import re, sys
num, label, path = sys.argv[1:]
s = open(path).read()
head = re.compile(
    r"\b(type|and)(\s+nonrec)?\s+(\([^()]*\)|[+-]?'\w+)(\s+\w+\s*=\s*(?:##V[^#]*##\s*)?(?:\([^()]*\)|'\w+)\s*"
    r"(?:(?:Stdlib\.)?(?:result|ref|list|t|Seq\.node|(?:\w+\.)*(?:Result|Either|Ref)\.t|(?:\w+\.)*either|Bat\w+\.result)\s*="
    r"|(?:Stdlib\.)?Seq\.t\b))")
def any_(params):
    ps = [p.strip() for p in params.strip("()").split(",")]
    return "(" + ", ".join(p if ":" in p else p + " : any" for p in ps) + ")"
s, n = head.subn(lambda m: m[1] + (m[2] or "") + " " + any_(m[3]) + m[4], s)
if n == 0:
    sys.exit(f"  [{num}] {label}: {path} not in the expected shape (0 matches)")
open(path, "w").write(s)
print(f"  [{num}] {label}: patched ({n}x).")
PYEOF
}

# stdlib_variant <num> <label> <file> <stdlib file> <regex> <old> <new>: as
# variant, for changes OxCaml made without changing its version: the copy with
# <new> is used when the compiler's <stdlib file> matches <regex>.
stdlib_variant() {
  local num=$1 label=$2 f=$3 lib=$4 re=$5 d ext stem
  d=$(dirname "$f"); ext=${f##*.}; stem=$(basename "$f" ".$ext")
  if [ ! -f "$d/$stem.newstdlib.$ext" ]; then
    mv "$f" "$d/$stem.upstream.$ext"
    cp "$d/$stem.upstream.$ext" "$d/$stem.newstdlib.$ext"
    cat >> "$d/dune" <<EOF

(rule
 (targets $stem.$ext)
 (deps $stem.upstream.$ext $stem.newstdlib.$ext)
 (action
  (with-stdout-to
   %{targets}
   (system
    "if grep -q '$re' '%{ocaml_where}/$lib'; then cat $stem.newstdlib.$ext; else cat $stem.upstream.$ext; fi"))))
EOF
  fi
  replace "$num" "$label" "$d/$stem.newstdlib.$ext" "$6" "$7"
}

vendored() { [ -e "$1" ] || { echo "  [$2] $3: not vendored. Skipping."; return 1; }; }

duniverse_patches() {
  local B=duniverse/batteries-included/src

  if vendored duniverse/yojson/lib/write.ml 35 yojson; then
    for w in intlit floatlit stringlit; do
      replace 35 "yojson write_$w" duniverse/yojson/lib/write.ml \
        "let write_$w = Buffer.add_string" "let write_$w ob s = Buffer.add_string ob s"
    done
  fi

  if vendored duniverse/ocaml-extlib/src 36 extlib; then
    extlib_patches 36 69 duniverse/ocaml-extlib/src
  fi

  if vendored vendor/camlpdf 37 camlpdf; then
    replace 37 "camlpdf Pdfutil.mem" vendor/camlpdf/pdfutil.ml \
      "let mem = List.mem" "let mem x l = List.mem x l"
    replace 37 "camlpdf inline image buffer" vendor/camlpdf/pdfops.ml \
      'iter (Buffer.add_string b) ["BI\n"' 'iter (fun s -> Buffer.add_string b s) ["BI\n"'
  fi

  if vendored vendor/cpdf-source/cpdfyojson.ml 38 "cpdf bundled yojson"; then
    for w in intlit floatlit stringlit; do
      replace 38 "cpdf yojson write_$w" vendor/cpdf-source/cpdfyojson.ml \
        "let write_$w = Buffer.add_string" "let write_$w ob s = Buffer.add_string ob s" all
    done
  fi

  if vendored duniverse/rocq/clib/int.ml 39 rocq; then
    replace 39 "rocq Int.List.mem" duniverse/rocq/clib/int.ml \
      "  let mem = List.memq" "  let mem x l = List.memq x l"
  fi

  if vendored duniverse/lwt/src/unix/lwt_unix.cppo.ml 40 lwt; then
    local L=duniverse/lwt/src/unix/lwt_unix.cppo.ml
    replace 40 "lwt recv" "$L" "let do_recv = if Sys.win32 then Unix.recv else stub_recv in" \
      "let do_recv fd buf pos len fl = if Sys.win32 then Unix.recv fd buf pos len fl else stub_recv fd buf pos len fl in"
    replace 40 "lwt send" "$L" "let do_send = if Sys.win32 then Unix.send else stub_send in" \
      "let do_send fd buf pos len fl = if Sys.win32 then Unix.send fd buf pos len fl else stub_send fd buf pos len fl in"
    replace 40 "lwt recvfrom" "$L" "let do_recvfrom = if Sys.win32 then Unix.recvfrom else stub_recvfrom in" \
      "let do_recvfrom fd buf pos len fl = if Sys.win32 then Unix.recvfrom fd buf pos len fl else stub_recvfrom fd buf pos len fl in"
    replace 40 "lwt sendto" "$L" "let do_sendto = if Sys.win32 then Unix.sendto else stub_sendto in" \
      "let do_sendto fd buf pos len fl a = if Sys.win32 then Unix.sendto fd buf pos len fl a else stub_sendto fd buf pos len fl a in"
  fi

  if vendored duniverse/eio/lib_eio/core/cells.ml 41 eio; then
    replace 41 "eio Cells fetch_and_add" duniverse/eio/lib_eio/core/cells.ml \
      "    | True -> Atomic.fetch_and_add" "    | True -> fun t delta -> Atomic.fetch_and_add t delta"
  fi

  if vendored duniverse/repr/src/repr 42 repr; then
    replace 42 "repr random bool" duniverse/repr/src/repr/type_random.ml \
      "  | Bool -> stage R.bool" "  | Bool -> stage (fun s -> R.bool s)"
    replace 42 "repr binary bytes" duniverse/repr/src/repr/type_binary.ml \
      "    | Prim (Bytes _) -> stage Bytes.to_string" "    | Prim (Bytes _) -> stage (fun b -> Bytes.to_string b)"
    # The partial application here is what makes to_bin's continuation local.
    replace 42 "repr to_bin" duniverse/repr/src/repr/type_binary.ml \
      "      seq (Buffer.add_string buf);" "      seq (fun s -> Buffer.add_string buf s);"
  fi

  if vendored duniverse/devkit/ocamlnet_lite/netstring_tstring.ml 43 devkit; then
    local D=duniverse/devkit/ocamlnet_lite/netstring_tstring.ml
    replace 43 "devkit string ops sub" "$D" $'    sub = String.sub;\n    substring = String.sub;' \
      $'    sub = (fun s p l -> String.sub s p l);\n    substring = (fun s p l -> String.sub s p l);'
    replace 43 "devkit string ops blit/index" "$D" $'    blit_to_bytes = Bytes.blit_string;\n    index_from = String.index_from;' \
      $'    blit_to_bytes = (fun s p b q l -> Bytes.blit_string s p b q l);\n    index_from = (fun s p c -> String.index_from s p c);'
    replace 43 "devkit string ops rindex" "$D" "    rindex_from = String.rindex_from;" \
      "    rindex_from = (fun s p c -> String.rindex_from s p c);"
    replace 43 "devkit bytes ops blit" "$D" "    blit_to_bytes = Bytes.blit;" \
      "    blit_to_bytes = (fun s p b q l -> Bytes.blit s p b q l);"
  fi

  if vendored duniverse/iter/src/Iter.ml 44 iter; then
    # A later partial application fixes Iter.iter's own parameter mode as local.
    replace 44 "iter concat_str" duniverse/iter/src/Iter.ml \
      "  iter (Buffer.add_string b) seq;" "  iter (fun s -> Buffer.add_string b s) seq;"
  fi

  if vendored "$B" 45 batteries; then
    after 45 "batteries Bytes" "$B/batBytes.ml" $'include Bytes\n' \
      $'let blit a b c d e = blit a b c d e\nlet blit_string a b c d e = blit_string a b c d e\n'
    after 45 "batteries Queue" "$B/batQueue.ml" $'include Queue\n' \
      $'let iter f q = iter f q\nlet fold f acc q = fold f acc q\nlet transfer q1 q2 = transfer q1 q2\n'
    after 45 "batteries UTF8.Buf" "$B/batUTF8.ml" $'  include Buffer\n  type buf = t\n' \
      $'  let add_string b s = add_string b s\n'
    after 45 "batteries String" "$B/batString.ml" $'include String\n' \
      $'let blit a b c d e = blit a b c d e\nlet index_from s i c = index_from s i c\nlet rindex_from s i c = rindex_from s i c\nlet index_from_opt s i c = index_from_opt s i c\nlet rindex_from_opt s i c = rindex_from_opt s i c\n'
    replace 45 "batteries String.Cap blit" "$B/batString.ml" \
      "  let blit          = Bytes.blit" "  let blit a b c d e = Bytes.blit a b c d e"
    after 45 "batteries Buffer" "$B/batBuffer.ml" $'include Buffer\n' \
      $'let add_bytes b s = add_bytes b s\nlet add_string b s = add_string b s\nlet blit src srcoff dst dstoff len = blit src srcoff dst dstoff len\n'
    replace 45 "batteries List.mem" "$B/batList.ml" $'let mem = List.mem\nlet memq = List.memq' \
      $'let mem x l = List.mem x l\nlet memq x l = List.memq x l'
    replace 45 "batteries File.chmod" "$B/batFile.ml" "let chmod = Unix.chmod" "let chmod f p = Unix.chmod f p"
    # OxCaml removed these deprecated Gc functions; stock 5.x implements both as ().
    after 45 "batteries Gc eventlog" "$B/batGc.ml" $'include Gc\n' \
      $'let eventlog_pause () = ()\nlet eventlog_resume () = ()\n'
    after 45 "batteries Random.State" "$B/batRandom.ml" $'module State =\nstruct\n  include Random.State\n' \
      $'  let int t n = int t n\n  let full_int t n = full_int t n\n  let int_in_range t ~min ~max = int_in_range t ~min ~max\n  let int32 t n = int32 t n\n  let int32_in_range t ~min ~max = int32_in_range t ~min ~max\n  let nativeint t n = nativeint t n\n  let nativeint_in_range t ~min ~max = nativeint_in_range t ~min ~max\n  let int64 t n = int64 t n\n  let int64_in_range t ~min ~max = int64_in_range t ~min ~max\n  let float t f = float t f\n'
    after 45 "batteries Bigarray.Array0" "$B/batBigarray.ml" $'##V>=4.5##module Array0 = struct\n##V>=4.5##  include Bigarray.Array0\n' \
      $'##V>=4.5##  let set a v = set a v\n'
    after 45 "batteries Unix" "$B/batUnix.ml" $'include Unix\n' "$(cat <<'BATUNIX'
let handle_unix_error f x = handle_unix_error f x
let accept ?cloexec a1 = accept ?cloexec a1
let access a0 a1 = access a0 a1
let chmod a0 a1 = chmod a0 a1
let chown a0 a1 a2 = chown a0 a1 a2
let create_process a0 a1 a2 a3 a4 = create_process a0 a1 a2 a3 a4
let create_process_env a0 a1 a2 a3 a4 a5 = create_process_env a0 a1 a2 a3 a4 a5
let dup ?cloexec a1 = dup ?cloexec a1
let dup2 ?cloexec a1 a2 = dup2 ?cloexec a1 a2
let execv a0 a1 = execv a0 a1
let execve a0 a1 a2 = execve a0 a1 a2
let execvp a0 a1 = execvp a0 a1
let execvpe a0 a1 a2 = execvpe a0 a1 a2
let getaddrinfo a0 a1 a2 = getaddrinfo a0 a1 a2
let getnameinfo a0 a1 = getnameinfo a0 a1
let getservbyname a0 a1 = getservbyname a0 a1
let initgroups a0 a1 = initgroups a0 a1
let lseek a0 a1 a2 = lseek a0 a1 a2
let mkdir a0 a1 = mkdir a0 a1
let mkfifo a0 a1 = mkfifo a0 a1
let pipe ?cloexec a1 = pipe ?cloexec a1
let putenv a0 a1 = putenv a0 a1
let read a0 a1 a2 a3 = read a0 a1 a2 a3
let recv a0 a1 a2 a3 a4 = recv a0 a1 a2 a3 a4
let recvfrom a0 a1 a2 a3 a4 = recvfrom a0 a1 a2 a3 a4
let rename a0 a1 = rename a0 a1
let send a0 a1 a2 a3 a4 = send a0 a1 a2 a3 a4
let send_substring a0 a1 a2 a3 a4 = send_substring a0 a1 a2 a3 a4
let sendto a0 a1 a2 a3 a4 a5 = sendto a0 a1 a2 a3 a4 a5
let sendto_substring a0 a1 a2 a3 a4 a5 = sendto_substring a0 a1 a2 a3 a4 a5
let single_write a0 a1 a2 a3 = single_write a0 a1 a2 a3
let single_write_substring a0 a1 a2 a3 = single_write_substring a0 a1 a2 a3
let socket ?cloexec a1 a2 a3 = socket ?cloexec a1 a2 a3
let socketpair ?cloexec a1 a2 a3 = socketpair ?cloexec a1 a2 a3
let truncate a0 a1 = truncate a0 a1
let utimes a0 a1 a2 = utimes a0 a1 a2
let waitpid a0 a1 = waitpid a0 a1
let write a0 a1 a2 a3 = write a0 a1 a2 a3
let write_substring a0 a1 a2 a3 = write_substring a0 a1 a2 a3
let link ?follow a1 a2 = link ?follow a1 a2
let symlink ?to_dir a1 a2 = symlink ?to_dir a1 a2
let read_bigarray a0 a1 a2 a3 = read_bigarray a0 a1 a2 a3
let write_bigarray a0 a1 a2 a3 = write_bigarray a0 a1 a2 a3
let single_write_bigarray a0 a1 a2 a3 = single_write_bigarray a0 a1 a2 a3
module LargeFile = struct
  include LargeFile
  let lseek a b c = lseek a b c
  let truncate a b = truncate a b
end
BATUNIX
)"$'\n'
  fi

  # These intrinsics are unknown to OxCaml, which rejects an unrecognised
  # [@@builtin]; stock ignores the attribute, and both call the C stub.
  if vendored duniverse/ocaml_intrinsics_kernel/src 48 ocaml_intrinsics_kernel; then
    local I=duniverse/ocaml_intrinsics_kernel/src m f
    for m in int32 int64 nativeint; do
      for f in clz ctz; do
        replace 48 "intrinsics ${m}_${f}_nonzero" "$I/$m.ml" \
          "\"caml_${m}_${f}_nonzero_unboxed_to_untagged\""$'\n    [@@noalloc] [@@builtin]' \
          "\"caml_${m}_${f}_nonzero_unboxed_to_untagged\""$'\n    [@@noalloc]'
      done
    done
    for f in float.ml float.mli; do
      for m in min max; do
        replace 48 "intrinsics $f float64_$m" "$I/$f" \
          "\"caml_sse2_float64_$m\""$'\n  [@@noalloc] [@@builtin]' "\"caml_sse2_float64_$m\""$'\n  [@@noalloc]'
      done
    done
  fi

  if vendored duniverse/ocaml-ctypes/src/ctypes/ctypes_memory.ml 49 ctypes; then
    local k
    for k in Genarray Array1 Array2 Array3; do
      replace 49 "ctypes bigarray_kind $k" duniverse/ocaml-ctypes/src/ctypes/ctypes_memory.ml \
        "  | $k -> $k.kind" "  | $k -> fun ba -> $k.kind ba"
    done
  fi

  # Only in jsoo's [@@if oxcaml] code: OxCaml's Const_untagged_char and the
  # 8- and 16-bit constants carry a Numbers.Int8.t / Numbers.Int16.t.
  local J=duniverse/js_of_ocaml/compiler/lib/ocaml_compiler.ml
  if vendored "$J" 50 js_of_ocaml; then
    replace 50 "jsoo small int constants" "$J" \
      $'  | Const_base (Const_int i)\n  | Const_base\n      ( Const_int8 i\n      | Const_int16 i\n      | Const_untagged_int i\n      | Const_untagged_int8 i\n      | Const_untagged_int16 i ) -> Int (Targetint.of_int_warning_on_overflow i)\n' \
      $'  | Const_base (Const_int i | Const_untagged_int i) ->\n      Int (Targetint.of_int_warning_on_overflow i)\n  | Const_base (Const_untagged_char i | Const_int8 i | Const_untagged_int8 i) ->\n      Int (Targetint.of_int_warning_on_overflow (Numbers.Int8.to_int i))\n  | Const_base (Const_int16 i | Const_untagged_int16 i) ->\n      Int (Targetint.of_int_warning_on_overflow (Numbers.Int16.to_int i))\n'
    # jsoo's own Targetint shadows the compiler's, which OxCaml now uses here.
    replace 50 "jsoo Const_nativeint" "$J" \
      $'  | Const_base (Const_nativeint i) | Const_base (Const_unboxed_nativeint i) ->\n      NativeInt (Int32.of_nativeint_warning_on_overflow i)\n' \
      $'  | Const_base (Const_nativeint i) | Const_base (Const_unboxed_nativeint i) ->\n      NativeInt\n        (Int32.of_nativeint_warning_on_overflow\n           (Int64.to_nativeint (Ocaml_common.Targetint.to_int64 i)))\n'
    replace 50 "jsoo Const_char" "$J" \
      $'  | Const_base (Const_char c) | Const_base (Const_untagged_char c) ->\n      Int (Targetint.of_int_exn (Char.code c))' \
      $'  | Const_base (Const_char c) -> Int (Targetint.of_int_exn (Char.code c))'
  fi

  if vendored duniverse/devkit/action.ml 51 devkit; then
    replace 51 "devkit random_int" duniverse/devkit/action.ml \
      $'  | None -> Random.int\n  | Some t -> Random.State.int t' \
      $'  | None -> (fun n -> Random.int n)\n  | Some t -> (fun n -> Random.State.int t n)'
    replace 51 "devkit reap_orphans" duniverse/devkit/httpev.ml \
      "Exn.catch (Unix.waitpid [Unix.WNOHANG]) 0" "Exn.catch (fun pid -> Unix.waitpid [Unix.WNOHANG] pid) 0"
    replace 51 "devkit Parallel waitpid" duniverse/devkit/parallel.ml \
      "Nix.restart (Unix.waitpid []) pid" "Nix.restart (fun pid -> Unix.waitpid [] pid) pid"
  fi

  # Its one caller applies it fully.
  if vendored duniverse/analyzer/src/util/std/gobRef.ml 52 goblint; then
    replace 52 "goblint GobRef.wrap" duniverse/analyzer/src/util/std/gobRef.ml \
      $'let wrap r x =\n  let x0 = !r in\n  r := x;\n  Fun.protect ~finally:(fun () -> r := x0)\n' \
      $'let wrap r x f =\n  let x0 = !r in\n  r := x;\n  Fun.protect ~finally:(fun () -> r := x0) f\n'
  fi

  # OxCaml's compilation unit names are Compilation_unit.t (as in OxCaml's own
  # vendored copy of this library).
  local RC=duniverse/ocaml-compiler-libs/src/read_cma/read_cma.ml
  if [ -e "$RC" ] || [ -e "${RC%.ml}.oxcaml.ml" ]; then
    variant 55 "ocaml-compiler-libs read_cma compunit_name" "$RC" \
      "let compunit_name Cmo_format.{ cu_name = Compunit name ; _ } = name" \
      "let compunit_name (cu : Cmo_format.compilation_unit_descr) = Compilation_unit.name_as_string cu.cu_name"
  fi

  # OxCaml's cmi_sign pairs the signature with a mode.
  local GEN=duniverse/base/shadow-stdlib/gen/gen.ml
  if [ -e "$GEN" ] || [ -e "${GEN%.ml}.oxcaml.ml" ]; then
    variant 56 "base shadow-stdlib gen cmi_sign" "$GEN" \
      "Printtyp.signature cmi.Cmi_format.cmi_sign" "Printtyp.signature (fst cmi.Cmi_format.cmi_sign)"
    # OxCaml moved Printtyp, Cmi_format and Subst out of compiler-libs.common
    # into compiler-libs.frontend, which stock lacks; bytecomp brings in the
    # right one on both.
    replace 57 "base shadow-stdlib gen compiler-libs" "${GEN%/*}/dune" \
      "(libraries str compiler-libs.common)" "(libraries str compiler-libs.common compiler-libs.bytecomp)"
  fi

  # base re-exports the stdlib's types from its .cmi; OxCaml's carry a kind
  # (`type t : k`), whose manifest must come after it. Never fires on stock.
  local MAP=duniverse/base/shadow-stdlib/gen/mapper.mll
  if vendored "$MAP" 53 base; then
    after 53 "base mapper kinded types" "$MAP" \
      $'  | "module Bigarray" _* { "" (* Don\'t deprecate it yet *) }\n' \
      $'  | "type " (params? as params) (id as id) " : " ([^ \'=\']* as kind) (_* as def)\n      { sprintf "type nonrec %s%s : %s = %sStdlib.%s%s\\n%s"\n          params id (String.trim kind)\n          params id\n          (if is_alias id || def = "" then "" else " " ^ def)\n          (match type_replacement id with\n           | Some replacement -> replace ~is_exn:false id replacement\n           | None -> deprecated_msg ~is_exn:false id) }\n\n'
  fi

  # OxCaml's 'a ref takes a value_or_null parameter, which an unannotated
  # `with type 'a ref :=` can't restate; the later `type 'a ref` shadows the
  # included one anyway. The Obj.magic arguments drop an ascription that the
  # stdlib's local parameters no longer satisfy.
  if vendored duniverse/base/src 58 base; then
    local BS=duniverse/base/src
    for f in import0.ml base.ml; do
      replace 58 "base $f ref" "$BS/$f" $'\n    with type \'a ref := \'a ref' ""
    done
    replace 58 "base Linked_queue0 iter" "$BS/linked_queue0.ml" \
      "Stdlib.Obj.magic (Stdlib.Queue.iter : ('a -> unit) -> 'a t -> unit)" "Stdlib.Obj.magic Stdlib.Queue.iter"
    replace 58 "base Linked_queue0 fold" "$BS/linked_queue0.ml" \
      "Stdlib.Obj.magic (Stdlib.Queue.fold : ('b -> 'a -> 'b) -> 'b -> 'a t -> 'b)" "Stdlib.Obj.magic Stdlib.Queue.fold"
    replace 58 "base Buffer length" "$BS/buffer.ml" \
      "(Stdlib.Obj.magic (Stdlib.Buffer.length : t -> int) : t -> int)" "(Stdlib.Obj.magic Stdlib.Buffer.length : t -> int)"
    replace 58 "base Buffer blit" "$BS/buffer.ml" \
      $'(Stdlib.Obj.magic\n     (Stdlib.Buffer.blit : Stdlib.Buffer.t -> int -> Bytes.t -> int -> int -> unit)\n    :' \
      $'(Stdlib.Obj.magic Stdlib.Buffer.blit\n    :'
    after 58 "base Buffer add_string/add_bytes" "$BS/buffer.ml" $'include Stdlib.Buffer\n' \
      $'\nlet add_string t s = Stdlib.Buffer.add_string t s\nlet add_bytes t b = Stdlib.Buffer.add_bytes t b\n'
  fi

  # OxCaml rejects %array_length on the abstract Permissioned.t (Jane Street's
  # oxcaml branch makes it a val too). The two anonymous modules only
  # type-check that S and Permissioned agree, which they no longer do.
  if vendored duniverse/core/core/src/array.ml 59 core; then
    local CA=duniverse/core/core/src/array.ml
    replace 59 "core Array.Permissioned length" "$CA" \
      "  external length : (('a, _) t[@local_opt]) -> int = \"%array_length\"" "  val length : (_, _) t -> int"
    replace 59 "core Array S/Permissioned checks" "$CA" \
      $'\nmodule _ (M : S) : sig\n  type (\'a, -\'perm) t_\n\n  include Permissioned with type (\'a, \'perm) t := (\'a, \'perm) t_\nend = struct\n  include M\n\n  type (\'a, -\'perm) t_ = \'a t\nend\n\nmodule _ (M : Permissioned) : sig\n  type \'a t_\n\n  include S with type \'a t := \'a t_\nend = struct\n  include M\n\n  type \'a t_ = (\'a, read_write) t\nend\n' ""
  fi

  if vendored duniverse/liquidsoap/src/lang/base 60 liquidsoap; then
    local LQ=duniverse/liquidsoap/src/lang/base
    replace 60 "liquidsoap Type_constraints.mem" "$LQ/types/type_constraints.ml" \
      "let mem = List.memq" "let mem x l = List.memq x l"
    replace 60 "liquidsoap kprint_string pager" "$LQ/lang_string.ml" \
      "f (print_string ~pager)" "f (fun s -> print_string ~pager s)"
    replace 60 "liquidsoap kprint_string buffer" "$LQ/lang_string.ml" \
      "f (Buffer.add_string ans);" "f (fun s -> Buffer.add_string ans s);"
  fi

  if vendored vendor/frama-c/src 61 frama-c; then
    local FC=vendor/frama-c/src
    replace 61 "frama-c Cmdline Queue.iter" "$FC/kernel_services/cmdline_parameters/cmdline.ml" \
      "(Pretty_utils.pp_iter Queue.iter " "(Pretty_utils.pp_iter (fun f q -> Queue.iter f q) "
    replace 61 "frama-c Parameter_builder mem" "$FC/kernel_services/cmdline_parameters/parameter_builder.ml" \
      "      let mem = List.mem"$'\n' "      let mem x l = List.mem x l"$'\n'
    replace 61 "frama-c Dotgraph add_label" "$FC/libraries/utils/dotgraph.ml" \
      "let add_label buffer = Buffer.add_string buffer.label" "let add_label buffer s = Buffer.add_string buffer.label s"
    replace 61 "frama-c Json save_buffer" "$FC/libraries/utils/json.mll" \
      "(dump (Buffer.add_string buffer) v" "(dump (fun s -> Buffer.add_string buffer s) v"
    replace 61 "frama-c Task cancel" "$FC/libraries/utils/task.ml" \
      "Array.iter (Queue.iter cancel) server.queue" "Array.iter (fun q -> Queue.iter cancel q) server.queue"
    replace 61 "frama-c Transfer_specification behaviors" "$FC/plugins/eva/engine/transfer_specification.ml" \
      "(List.exists (List.mem behavior) complete_behaviors)" "(List.exists (fun l -> List.mem behavior l) complete_behaviors)"
  fi

  # The list's constructors resolve through the expected type, which OxCaml
  # doesn't propagate back through `|>`.
  if vendored vendor/infer/infer/src 62 infer; then
    local IS=vendor/infer/infer/src
    for s in print_string prerr_string; do
      replace 62 "infer IStd.$s" "$IS/istd/IStd.ml" "fun _ -> Stdlib.$s" "fun _ s -> Stdlib.$s s"
    done
    replace 62 "infer taint dummy matchers" "$IS/pulse/PulseTaintOperations.ml" \
      $'  [ ClassAndMethodNames\n' $'  ( [ ClassAndMethodNames\n'
    replace 62 "infer taint dummy matchers type" "$IS/pulse/PulseTaintOperations.ml" \
      $'      ; exclude_names= None } ]\n  |> List.map ~f:dummy_matcher_of_procedure_matcher' \
      $'      ; exclude_names= None } ]\n    : Unit.procedure_matcher list )\n  |> List.map ~f:dummy_matcher_of_procedure_matcher'
  fi

  # oxcaml#5462 made option's parameter `any`, which a re-export with
  # constructors must restate. Base's and ppx_yojson_conv_lib's constructors are
  # used qualified, so those keep them; odoc-parser's are not, so it drops them.
  local OPT=$'type \'a t = \'a option =\n  | None\n  | Some of \'a\n'
  if vendored duniverse/base/src 66 base; then
    for f in option.ml option.mli; do
      variant 66 "base $f Option.t" "duniverse/base/src/$f" "$OPT" "${OPT/\'a t/(\'a : any) t}"
    done
  fi
  if vendored duniverse/ppx_yojson_conv_lib 66 ppx_yojson_conv_lib; then
    variant 66 "ppx_yojson_conv_lib Option.t" duniverse/ppx_yojson_conv_lib/ppx_yojson_conv_lib.ml \
      "  type 'a t = 'a option =" "  type ('a : any) t = 'a option ="
  fi
  if vendored duniverse/ocamlformat/vendor/odoc-parser 66 odoc-parser; then
    for f in compat.ml compat.mli; do
      replace 66 "odoc-parser $f Option.t" "duniverse/ocamlformat/vendor/odoc-parser/$f" \
        "type 'a t = 'a option = None | Some of 'a" "type 'a t = 'a option"
    done
  fi

  # OxCaml main made result, Either.t, Seq.node, ref and list `any` in their
  # parameters too; every re-export with constructors restates them (71).
  local f
  for f in \
    duniverse/rresult/src/rresult.ml duniverse/rresult/src/rresult.mli \
    duniverse/result/result-as-alias-4.08.ml duniverse/either/src/either-as-alias.ml \
    duniverse/dune_/otherlibs/configurator/src/import.ml \
    $B/batSeq.mli $B/batInnerPervasives.ml $B/batEither.mli \
    duniverse/base/src/import0.ml \
    duniverse/ppx_deriving/src/runtime/ppx_deriving_runtime.cppo.ml \
    duniverse/ppx_deriving/src/runtime/ppx_deriving_runtime.cppo.mli \
    duniverse/ppx_deriving_yojson/src/ppx_deriving_yojson_runtime.mli \
    duniverse/result/result-as-alias.ml \
    $B/batSeq.ml $B/batEither.ml $B/batPervasives.mli $B/batList.ml $B/batList.mli \
    $B/batResult.ml $B/batResult.mli \
    duniverse/base/src/result.ml duniverse/base/src/result.mli \
    duniverse/base/src/ref.ml duniverse/base/src/ref.mli \
    duniverse/irmin/src/irmin/reversed_list.ml \
    duniverse/octavius/src/octavius.ml duniverse/octavius/src/octavius.mli \
    duniverse/bos/src/bos_setup.ml duniverse/bos/src/bos_setup.mli; do
    vendored "$(dirname "$f")" 71 "$f" && variant 71 "$f any" "$f" --any
  done

  # oxcaml#7732 gave the channel, Bytes and Marshal functions more local
  # parameters (73).
  if vendored duniverse/menhir/pprint 73 pprint; then
    replace 73 "pprint channel_output" duniverse/menhir/pprint/src/PPrintEngine.ml \
      $'  method char = output_char channel\n  method substring = output_substring channel\n' \
      $'  method char c = output_char channel c\n  method substring s i l = output_substring channel s i l\n'
    replace 73 "pprint buffer_output" duniverse/menhir/pprint/src/PPrintEngine.ml \
      $'  method substring = Buffer.add_substring buffer\n' $'  method substring s i l = Buffer.add_substring buffer s i l\n'
  fi
  if vendored duniverse/menhir/src 73 menhir; then
    replace 73 "menhir Printer.Make output_substring" duniverse/menhir/src/printer.ml \
      "    let output_substring = output_substring"$'\n' "    let output_substring c s i l = output_substring c s i l"$'\n'
    replace 73 "menhir Printer.MakeBuffered output_substring" duniverse/menhir/src/printer.ml \
      "    let output_substring = Buffer.add_substring"$'\n' "    let output_substring b s i l = Buffer.add_substring b s i l"$'\n'
  fi
  if vendored duniverse/biniou 73 biniou; then
    replace 73 "biniou Bi_outbuf.flush_to_channel" duniverse/biniou/src/bi_outbuf.ml \
      "flush_to_output (output_substring oc)" "flush_to_output (fun s i l -> output_substring oc s i l)"
  fi
  if vendored duniverse/sexplib 73 sexplib; then
    after 73 "sexplib Quoted_string_buffer" duniverse/sexplib/src/lexer.mll $'        include Buffer\n' \
      $'        let add_subbytes b s o l = add_subbytes b s o l\n'
  fi
  if vendored duniverse/ocaml-csv 73 csv; then
    replace 73 "csv rstrip_substring" duniverse/ocaml-csv/src/csv.pp.ml \
      "else Bytes.sub_string);" "else (fun b o l -> Bytes.sub_string b o l));"
  fi
  if vendored duniverse/devkit/ocamlnet_lite 73 devkit; then
    local m NT=duniverse/devkit/ocamlnet_lite/netstring_tstring.ml
    replace 73 "devkit Netstring_tstring kind sub" "$NT" \
      $'  | String_kind -> Bytes.sub_string\n  | Bytes_kind -> Bytes.sub\n' \
      $'  | String_kind -> (fun b o l -> Bytes.sub_string b o l)\n  | Bytes_kind -> (fun b o l -> Bytes.sub b o l)\n'
    for m in text:Open_text bin:Open_binary; do
      replace 73 "devkit Files.open_out_append_${m%:*}" duniverse/devkit/files.ml \
        "let open_out_append_${m%:*} = open_out_gen [Open_wronly;Open_append;Open_creat;${m#*:}] 0o644" \
        "let open_out_append_${m%:*} f = open_out_gen [Open_wronly;Open_append;Open_creat;${m#*:}] 0o644 f"
    done
    replace 73 "devkit bytes ops sub" "$NT" \
      $'    sub = Bytes.sub;\n    substring = Bytes.sub_string;\n    subbytes = Bytes.sub;\n' \
      $'    sub = (fun b o l -> Bytes.sub b o l);\n    substring = (fun b o l -> Bytes.sub_string b o l);\n    subbytes = (fun b o l -> Bytes.sub b o l);\n'
  fi
  if vendored duniverse/rocq/vernac 73 rocq; then
    replace 73 "rocq Topfmt.with_output_to" duniverse/rocq/vernac/topfmt.ml \
      "with_fp ch (output_substring ch)" "with_fp ch (fun s i l -> output_substring ch s i l)"
  fi
  if vendored vendor/camlpdf 73 camlpdf; then
    for f in seek_out:p output_byte:b output_string:s; do
      replace 73 "camlpdf output_of_channel ${f%:*}" vendor/camlpdf/pdfio.ml \
        "   ${f%:*} = ${f%:*} ch;" "   ${f%:*} = (fun ${f#*:} -> ${f%:*} ch ${f#*:});"
    done
  fi
  if vendored duniverse/devkit 73 devkit; then
    replace 73 "devkit Nix output_process" duniverse/devkit/nix.ml \
      "~write:(output_char cout)" "~write:(fun c -> output_char cout c)" all
  fi
  if vendored vendor/frama-c/src 73 frama-c; then
    replace 73 "frama-c Channel.unsafe_really_input" vendor/frama-c/src/libraries/utils/channel.ml \
      "    Stdlib.unsafe_really_input chan"$'\n' "    (fun b o l -> Stdlib.unsafe_really_input chan b o l)"$'\n'
    replace 73 "frama-c Channel.output_value" vendor/frama-c/src/libraries/utils/channel.ml \
      "    Stdlib.output_value chan"$'\n' "    (fun v -> Stdlib.output_value chan v)"$'\n'
    replace 73 "frama-c Json.save_channel" vendor/frama-c/src/libraries/utils/json.mll \
      "(dump (output_string out) v" "(dump (fun s -> output_string out s) v"
  fi
  if vendored duniverse/js_of_ocaml 73 js_of_ocaml; then
    replace 73 "jsoo Pretty_print.to_out_channel" duniverse/js_of_ocaml/compiler/lib/pretty_print.ml \
      "; output = output_substring ch" "; output = (fun s i l -> output_substring ch s i l)"
  fi
  if vendored duniverse/ocamlformat 73 ocamlformat; then
    replace 73 "ocamlformat Format_ out_channel" duniverse/ocamlformat/vendor/ocamlformat_support/format_.ml \
      "state.pp_out_string <- output_substring oc;" "state.pp_out_string <- (fun s i l -> output_substring oc s i l);"
    replace 73 "ocamlformat Format_.make_synchronized_formatter" duniverse/ocamlformat/vendor/ocamlformat_support/format_.ml \
      "let output' = Buffer.add_substring buf in" "let output' s i l = Buffer.add_substring buf s i l in"
    replace 73 "ocamlformat Format_.synchronized_formatter_of_out_channel" duniverse/ocamlformat/vendor/ocamlformat_support/format_.ml \
      "make_synchronized_formatter (output_substring oc)" "make_synchronized_formatter (fun s i l -> output_substring oc s i l)"
    replace 73 "ocamlformat Format_.formatter_of_buffer" duniverse/ocamlformat/vendor/ocamlformat_support/format_.ml \
      "make_formatter (Buffer.add_substring b) ignore" "make_formatter (fun s i l -> Buffer.add_substring b s i l) ignore"
    replace 73 "ocamlformat Format_.formatter_of_out_channel" duniverse/ocamlformat/vendor/ocamlformat_support/format_.ml \
      "make_formatter (output_substring oc)" "make_formatter (fun s i l -> output_substring oc s i l)"
  fi
  if vendored duniverse/xmlm 73 xmlm; then
    xmlm_make_output duniverse/xmlm/src/xmlm.ml
  fi
  if vendored vendor/cpdf-source/cpdfxmlm.ml 73 "cpdf bundled xmlm"; then
    xmlm_make_output vendor/cpdf-source/cpdfxmlm.ml
  fi
  if vendored "$B" 73 batteries; then
    local w ints=$'\n'
    for w in uint8 int8 {uint16,int16,int32,int64}_{ne,be,le}; do
      ints+="let get_$w b i = get_$w b i"$'\n'"let set_$w b i v = set_$w b i v"$'\n'
    done
    after 73 "batteries Bytes" "$B/batBytes.ml" $'let blit_string a b c d e = blit_string a b c d e\n' \
      $'let sub b o l = sub b o l\nlet sub_string b o l = sub_string b o l'"$ints"
    after 73 "batteries Buffer" "$B/batBuffer.ml" $'let blit src srcoff dst dstoff len = blit src srcoff dst dstoff len\n' \
      $'let add_substring b s o l = add_substring b s o l\nlet add_subbytes b s o l = add_subbytes b s o l\nlet add_substitute b f s = add_substitute b f s\n'
    after 73 "batteries Marshal" "$B/batMarshal.ml" $'include Marshal\n' \
      $'let to_buffer b o l v f = to_buffer b o l v f\nlet from_bytes b o = from_bytes b o\nlet from_string s o = from_string s o\nlet data_size b o = data_size b o\nlet total_size b o = total_size b o\n'
    replace 73 "batteries String.Cap sub" "$B/batString.ml" \
      "  let sub           = Bytes.sub" "  let sub s o l = Bytes.sub s o l"
    # The .ml takes S from `include Digest`, whose channel argument is now local.
    replace 73 "batteries Digest.S" "$B/batDigest.mli" \
      "$(cat <<'DIGEST'
##V>=5.2##module type S = sig
##V>=5.2##  type t = string
##V>=5.2##  val hash_length : int
##V>=5.2##  val compare : t -> t -> int
##V>=5.2##  val equal : t -> t -> bool
##V>=5.2##  val string : string -> t
##V>=5.2##  val bytes : bytes -> t
##V>=5.2##  val substring : string -> int -> int -> t
##V>=5.2##  val subbytes : bytes -> int -> int -> t
##V>=5.2##  val channel : Stdlib.in_channel -> int -> t
##V>=5.2##  val file : string -> t
##V>=5.2##  val output : Stdlib.out_channel -> t -> unit
##V>=5.2##  val input : Stdlib.in_channel -> t
##V>=5.2##  val to_hex : t -> string
##V>=5.2##  val of_hex : string -> t
##V>=5.2##end
DIGEST
)" "##V>=5.2##module type S = Digest.S"
  fi
  if vendored duniverse/stdio/src 73 stdio; then
    local io f
    for io in in out; do
      replace 73 "stdio ${io}_channel seek" "duniverse/stdio/src/${io}_channel.ml" \
        "let seek = Stdlib.LargeFile.seek_$io"$'\n' "let seek t p = Stdlib.LargeFile.seek_$io t p"$'\n'
      replace 73 "stdio ${io}_channel set_binary_mode" "duniverse/stdio/src/${io}_channel.ml" \
        "let set_binary_mode = Stdlib.set_binary_mode_$io"$'\n' "let set_binary_mode t b = Stdlib.set_binary_mode_$io t b"$'\n'
    done
    for f in output_string output_bytes output_char output_byte output_binary_int output_value Buffer.output_buffer; do
      replace 73 "stdio out_channel ${f#*.}" duniverse/stdio/src/out_channel.ml \
        "let ${f#*.} = Stdlib.$f"$'\n' "let ${f#*.} t x = Stdlib.$f t x"$'\n'
    done
  fi
  if vendored duniverse/spelll 73 spelll; then
    replace 73 "spelll debug_print" duniverse/spelll/src/Spelll.ml \
      "let debug_print = debug_print output_char" "let debug_print = debug_print (fun oc c -> output_char oc c)"
  fi
}

xmlm_make_output() {
  replace 73 "$1 make_output channel" "$1" \
    "| \`Channel c -> (output_substring c), (output_char c)" \
    "| \`Channel c -> (fun s p l -> output_substring c s p l), (fun ch -> output_char c ch)"
  replace 73 "$1 make_output buffer" "$1" \
    "| \`Buffer b -> (Std_buffer.add_substring b), (Std_buffer.add_char b)" \
    "| \`Buffer b -> (fun s p l -> Std_buffer.add_substring b s p l), (fun c -> Std_buffer.add_char b c)"
}

# extlib's List/String re-export stdlib functions through `include`, and
# ExtList.List.t re-exports list's constructors.
extlib_patches() {
  local num=$1 list_num=$2 d=$3
  after "$num" "extlib List" "$d/extList.ml" $'include List\n' \
    $'\nlet mem x t = mem x t\nlet memq x t = memq x t\n'
  after "$num" "extlib String" "$d/extString.ml" $'include String\n' \
    $'\nlet blit a b c d e = blit a b c d e\nlet index_from a b c = index_from a b c\nlet index_from_opt a b c = index_from_opt a b c\nlet rindex_from a b c = rindex_from a b c\nlet rindex_from_opt a b c = rindex_from_opt a b c\n'
  replace 73 "extlib Std.output_file" "$d/std.ml" \
    "(fun () -> close_out ch) (output_string ch) text" "(fun () -> close_out ch) (fun t -> output_string ch t) text"
  replace "$list_num" "extlib List.t" "$d/extList.mli" \
    $'type \'a t = \'a list\n#if OCAML >= 408\n    = [] | (::) of \'a * \'a list\n#endif\n' \
    $'type \'a t = \'a list\n'
}

# Patches to files the ppx expansion rewrites, so they match its output.
post_expand_patches() {
  local POST_EXPAND=1
  # core re-exports Base.Option, whose parameter is now `any` (66).
  if vendored duniverse/core/core/src 66 core; then
    variant 66 "core option.mli Base.Option" duniverse/core/core/src/option.mli \
      "end with type 'a  t :=  'a option" "end with type ('a : any) t :=  'a option"
  fi
  # core re-exports base's Result.t and Ref.t, and stdlib's in its OxCaml-only
  # core_pervasives (71).
  if vendored duniverse/core/core/src 71 core; then
    local C=duniverse/core/core/src
    for f in result.ml result.mli ref.mli; do
      variant 71 "core $f any" "$C/$f" --any
    done
    replace 71 "core ref.mli Base.Ref" "$C/ref.oxcaml.mli" \
      "include Base.Ref end with type 'a  t :=" "include Base.Ref end with type ('a : any) t :="
    replace 71 "core result.mli Base.Result" "$C/result.oxcaml.mli" \
      "of Base.Result with type ('a, 'b)  t :=" "of Base.Result with type ('a : any, 'b : any) t :="
    # Its OxCaml-only core_pervasives must also declare ref, ! and := as the
    # stdlib does: layout-polymorphic on OxCaml main (the last two renamed), not
    # before.
    local CP=$C/core_pervasives.oxcaml.mli
    if [ -f "$CP" ] && ! grep -q "type ('a : any) ref" "$CP"; then
      any_params 71 "core core_pervasives.oxcaml.mli any" "$CP"
    fi
    stdlib_variant 71 "core_pervasives ref" "$CP" stdlib.mli field0_singleton \
      $'external ref : \'a -> ((\'a ref)[@local_opt ]) = "%makemutable"' \
      $'external ref : (\'a : any). \'a -> ((\'a ref)[@local_opt ]) = "%makemutable"[@@layout_poly ]'
    CP=$C/core_pervasives.oxcaml.newstdlib.mli
    replace 71 "core_pervasives !" "$CP" \
      $'external (!) : ((\'a ref)[@local_opt ]) -> \'a = "%field0"' \
      $'external (!) : (\'a : any). ((\'a ref)[@local_opt ]) -> \'a = "%field0_singleton"[@@layout_poly ]'
    replace 71 "core_pervasives :=" "$CP" \
      $'external (:=) : ((\'a ref)[@local_opt ]) -> \'a -> unit = "%setfield0"' \
      $'external (:=) : (\'a : any). ((\'a ref)[@local_opt ]) -> \'a -> unit = "%setfield0_singleton"[@@layout_poly ]'
  fi
  if vendored duniverse/int_repr/src 73 int_repr; then
    replace 73 "int_repr Make_get(Bytes)" duniverse/int_repr/src/int_repr.ml \
      "    include (Make_get)(Bytes)"$'\n' \
      "    include (Make_get)(struct include Bytes let get_uint8 b i = get_uint8 b i let get_uint16_ne b i = get_uint16_ne b i let get_int32_ne b i = get_int32_ne b i let get_int64_ne b i = get_int64_ne b i end)"$'\n'
    replace 73 "int_repr Make_set(Bytes)" duniverse/int_repr/src/int_repr.ml \
      "    include (Make_set)(Bytes)"$'\n' \
      "    include (Make_set)(struct include Bytes let set_uint8 b i v = set_uint8 b i v let set_uint16_ne b i v = set_uint16_ne b i v let set_int32_ne b i v = set_int32_ne b i v let set_int64_ne b i v = set_int64_ne b i v end)"$'\n'
  fi
  # core_pervasives.ml is `include Stdlib` against an .mli with stock types;
  # unsafe_really_input is only in OxCaml's Stdlib, hence the split (73).
  if vendored duniverse/core/core/src 73 core; then
    variant 73 "core core_pervasives.ml" duniverse/core/core/src/core_pervasives.ml $'include Stdlib\n' "$(cat <<'CORE'
include Stdlib
let open_out_gen m p f = open_out_gen m p f
let open_in_gen m p f = open_in_gen m p f
let output c b o l = output c b o l
let output_substring c s o l = output_substring c s o l
let input c b o l = input c b o l
let really_input c b o l = really_input c b o l
let unsafe_really_input c b o l = unsafe_really_input c b o l
let really_input_string c n = really_input_string c n
let output_char c x = output_char c x
let output_string c x = output_string c x
let output_bytes c x = output_bytes c x
let output_byte c x = output_byte c x
let output_binary_int c x = output_binary_int c x
let output_value c x = output_value c x
let seek_out c p = seek_out c p
let seek_in c p = seek_in c p
let set_binary_mode_out c b = set_binary_mode_out c b
let set_binary_mode_in c b = set_binary_mode_in c b
module LargeFile = struct
  include LargeFile
  let seek_out c p = seek_out c p
  let seek_in c p = seek_in c p
end
CORE
)"$'\n'
  fi
  if vendored vendor/infer/infer/src/IR 73 infer; then
    replace 73 "infer ErlangTypeName.calculate_hash" vendor/infer/infer/src/IR/ErlangTypeName.ml \
      "(Fn.flip Stdlib.Bytes.get_int64_be 0)" "(fun b -> Stdlib.Bytes.get_int64_be b 0)"
  fi
  if vendored duniverse/liquidsoap/src/lang/base 73 liquidsoap; then
    replace 73 "liquidsoap Lang_string.print_string" duniverse/liquidsoap/src/lang/base/lang_string.ml \
      "let default = output_string stdout in" "let default s = output_string stdout s in"
  fi
  # oxcaml#7408 added a mentionability to Env_module; the OxCaml version is
  # unchanged, so its compiler-libs tells them apart (73).
  if vendored duniverse/js_of_ocaml/compiler/lib/ocaml_compiler.oxcaml.ml 73 js_of_ocaml; then
    stdlib_variant 73 "jsoo Env_module mentionability" duniverse/js_of_ocaml/compiler/lib/ocaml_compiler.oxcaml.ml \
      compiler-libs/env.mli mentionability \
      "Env.Env_module (summary, ident, _, _, _, _))[@if oxcaml]" "Env.Env_module (summary, ident, _, _, _, _, _))[@if oxcaml]"
  fi
  # irmin's Reversed_list.t is list, so its parameter is `any` too when list's
  # is (71).
  if vendored duniverse/irmin/src/irmin 71 irmin; then
    stdlib_variant 71 "irmin reversed_list.mli any" duniverse/irmin/src/irmin/reversed_list.mli \
      list.mli 'any) t = .a list' $'type \'a t =\n  | [] ' $'type (\'a : any) t =\n  | [] '
  fi
}

infer_patches() {
  local src=$1
  extlib_patches 46 70 "$src/extlib/src"
  # OxCaml records the pack prefix in the .cmi too, so interfaces and bytecode
  # must be compiled with -for-pack like the native code; stock OCaml accepts it.
  local rule
  for rule in .ml.cmo .mli.cmi; do
    replace 47 "javalib $rule -for-pack" "$src/javalib/src/Makefile" \
      "$rule:"$'\n\t$(OCAMLC) $(INCLUDE) -I ptrees -c $<' "$rule:"$'\n\t$(OCAMLC) $(INCLUDE) -I ptrees $(FOR_PACK) -c $<'
    replace 47 "sawja $rule -for-pack" "$src/sawja/src/Makefile" \
      "$rule:"$'\n\t$(OCAMLC) $(INCLUDE) -c $<' "$rule:"$'\n\t$(OCAMLC) $(INCLUDE) $(FOR_PACK) -c $<'
  done
}

case "${1:-}" in
  "") duniverse_patches ;;
  post-expand) post_expand_patches ;;
  infer) infer_patches "${2:?usage: setup-oxcaml.sh infer <dir>}" ;;
  *) echo "usage: setup-oxcaml.sh [post-expand | infer <dir>]" >&2; exit 2 ;;
esac
