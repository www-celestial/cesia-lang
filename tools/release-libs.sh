#!/usr/bin/env bash
# Builds the C libraries a release holds beside its binary, so that nothing has to be installed by hand:
# tools/release-libs.sh SYSTEM FOLDER puts them in FOLDER/lib, their licenses in FOLDER/lib/licenses. Run from the root of the
# repository by the release job of the CI, which keeps FOLDER in its cache: a version changed here builds them again.
#   linux-x86_64     OpenBLAS (BLAS and LAPACK, the kernels of every processor, no Fortran), libsodium, OpenSSL 3.5, its
#                    long-term version (QUIC needs 3.5: the systems of Ubuntu 22.04 and 24.04 have 3.0), and ngtcp2 on it.
#   macos-arm64      libsodium, OpenSSL 3.5 and ngtcp2; BLAS and LAPACK are macOS's own, Accelerate.
#   windows-x86_64   OpenBLAS as its project publishes it for Windows, libsodium and OpenSSL 3.5 as on macOS, built in the
#                    shell of MSYS2 for UCRT64 (msys2 -c), whose make, perl, python and gcc it needs.
# All three hold SQLite: built from its amalgamation, the DLL that sqlite.org publishes on Windows. Linux and macOS hold
# libvips for std/image, with its codecs, fonts and colour inside it, as the package of sharp publishes it (one library
# that needs only the system's C and C++ libraries; std/image doesn't run on Windows yet). OpenSSL finds the
# system's authorities in /etc/ssl on Linux and macOS (its OPENSSLDIR), where Debian, Ubuntu, Arch, Alpine, openSUSE and
# macOS keep them; std/tls also reads Fedora's and RHEL's bundle. ngtcp2 is QUIC for std/quic, with its crypto for
# OpenSSL's own QUIC TLS API (libngtcp2_crypto_ossl); not on Windows yet, where std/quic doesn't run. All three hold
# zlib, brotli and zstd for std/compress, gzip and deflate, br and zstd: a system has the first, rarely the others.
# The names are those c.Open and the BLAS search ask for: see src/sys/c.ml and src/sys/linalg.ml.
set -eu
system=$1
root=$PWD
out=$(mkdir -p "$2" && cd "$2" && pwd)
openblas=0.3.28 sodium=1.0.20 openssl=3.5.9 ngtcp2=1.26.0
openblas_sha256=f1003466ad074e9b0c8d421a204121100b0751c96fc6fcf3d1456bd12f8a00a1
openblas_win_sha256=4cbd0e5daa3fb083b18f5e5fa6eefe79e2f2c51a6d539f98a3c6309a21160042
sodium_sha256=ebb65ef6ca439333c2bb41a0c1990587288da07f6c7fd07cb3a18cc18d30ce19
openssl_sha256=603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a
ngtcp2_sha256=7804aa0fa1c39942ba322a90805824c37231f7675b08d0c3cc4332858a7b085e
# The versions Arch Linux ships as of 1.3.0; zstd 1.6.0 was two weeks old.
zlib=1.4 brotli=1.2.1 zstd=1.5.7
zlib_sha256=02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584
brotli_sha256=98d35d11a78dc453aebb7d10c3748f3f73ff78c8267c0dc697b8631f67bf7e8f
zstd_sha256=eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3
# SQLite: its release, and the SHA3-256 of its files that sqlite.org publishes.
sqlite=3540100 sqlite_year=2026 sqlite_version=3.54.1
sqlite_sha3=92281c86e2957f9b9305890f9ac04204caa7b677cc868dc326d942689df28e30
sqlite_dll_sha3=c2d09c8babb9399277055c057c97a53f1ffd7c5f11d0c1f2118ffdfa39f2daa4
# libvips 8.18.8 as sharp-libvips 1.3.5 publishes it on npm, built by its project's CI from github.com/lovell/sharp-libvips
# with a provenance (SLSA) that npm checks: the fingerprints match the sha512 npm publishes for each package.
vips=8.18.8 vips_package=1.3.5
vips_linux_sha256=608d489355053a22215a3f6cf0f5741f907c3b5ff38b7fb5c9f4e84e8298e008
vips_macos_sha256=621dcd7e48eabaa250f822f6cba9aabc77fc1349c448e1c2e46837c9049f4e70
work=$(mktemp -d)
lib="$out/lib"
mkdir -p "$lib/licenses"
cd "$work"
fetch() { curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$2" "$1"; }
# A download checked against its SHA-256 before anything reads it. The fingerprints were checked by hand at each change of
# version: OpenSSL's against the .sha256 it publishes, libsodium's against its minisign signatures, ngtcp2's against the
# PGP signature of its release (.asc, key 516B622918D15C478AB1EA3A5339A2BE82E07DEC, Tatsuhiro Tsujikawa), OpenBLAS's
# source against the archive of its git tag; OpenBLAS publishes none for its Windows zip, so that one is the file as
# fetched then. zlib's against the digest GitHub keeps for its release's file, zstd's against the .sha256 it publishes
# beside it; brotli publishes no source but the archive of its git tag, whose fingerprint is that archive's as fetched.
get() {  # url, file, sha256
  fetch "$1" "$2"
  have=$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$2")
  [ "$have" = "$3" ] || { echo "$2: SHA-256 $have, not $3." >&2; exit 1; }
}
jobs=$(getconf _NPROCESSORS_ONLN 2> /dev/null || echo 4)

# A download of SQLite, checked against the fingerprint above before anything reads it.
get_sqlite() {  # file, sha3
  fetch "https://www.sqlite.org/$sqlite_year/$1" "$1"
  have=$(python3 -I -c 'import hashlib, sys; print(hashlib.sha3_256(open(sys.argv[1], "rb").read()).hexdigest())' "$1")
  [ "$have" = "$2" ] || { echo "$1: SHA3-256 $have, not $2." >&2; exit 1; }
  printf 'The author disclaims copyright to this source code. In place of a legal notice, here is a blessing:\n\n    May you do good and not evil.\n    May you find forgiveness for yourself and forgive others.\n    May you share freely, never taking more than you give.\n' > "$lib/licenses/SQLite.txt"
}

# The amalgamation, with what Cesia doesn't use left out: no extension loading, no shared cache, no double-quoted texts.
# -ffp-contract=off, as for Cesia's own C (the file dune): no product fused with an add into one rounding, which GCC on
# arm64 and Clang on macOS do by default, so that its floats, read from a text, written or computed, have the same bits
# on every system. Cesia reads no float from libsodium or OpenSSL; OpenBLAS picks its kernels, in assembly, by processor
# at run time, so that its sums follow the processor whatever the flags of its C.
build_sqlite() {  # output file, then the flags that name it
  get_sqlite "sqlite-amalgamation-$sqlite.zip" "$sqlite_sha3"
  unzip -q "sqlite-amalgamation-$sqlite.zip"
  cc -O2 -ffp-contract=off -fPIC -shared -DSQLITE_DQS=0 -DSQLITE_DEFAULT_MEMSTATUS=0 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_OMIT_DEPRECATED \
    -DSQLITE_OMIT_SHARED_CACHE -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_MATH_FUNCTIONS -DSQLITE_THREADSAFE=1 \
    "sqlite-amalgamation-$sqlite/sqlite3.c" -o "$lib/$1" "${@:2}" -lpthread -lm
}

build_openblas() {
  get "https://github.com/OpenMathLib/OpenBLAS/releases/download/v$openblas/OpenBLAS-$openblas.tar.gz" openblas.tgz "$openblas_sha256"
  tar -xzf openblas.tgz
  # TARGET=GENERIC: the code common to every processor is built for any x86-64, as Debian builds it, and not for the
  # processor of the machine that builds, which OpenBLAS may not know (a runner newer than this version stopped the build
  # in getarch_2nd); with DYNAMIC_ARCH the kernels of each processor are still all built and picked at run time.
  make -C "OpenBLAS-$openblas" -j"$jobs" TARGET=GENERIC DYNAMIC_ARCH=1 NOFORTRAN=1 C_LAPACK=1 USE_OPENMP=0 NUM_THREADS=64 \
    libs shared > /dev/null
  cp -L "OpenBLAS-$openblas/libopenblas.so.0" "$lib/"
  cp "OpenBLAS-$openblas/LICENSE" "$lib/licenses/OpenBLAS.txt"
}

build_sodium() {
  get "https://download.libsodium.org/libsodium/releases/libsodium-$sodium.tar.gz" sodium.tgz "$sodium_sha256"
  tar -xzf sodium.tgz
  (cd "libsodium-$sodium" && ./configure --disable-static --prefix="$work/prefix" > /dev/null && make -j"$jobs" install > /dev/null)
  cp "libsodium-$sodium/LICENSE" "$lib/licenses/libsodium.txt"
}

build_openssl() {  # target, then more options of Configure
  get "https://github.com/openssl/openssl/releases/download/openssl-$openssl/openssl-$openssl.tar.gz" openssl.tgz "$openssl_sha256"
  tar -xzf openssl.tgz
  (cd "openssl-$openssl" && ./Configure "$1" shared no-tests --prefix="$work/prefix" --libdir=lib "${@:2}" > /dev/null &&
    make -j"$jobs" > /dev/null && make install_sw > /dev/null)
  cp "openssl-$openssl/LICENSE.txt" "$lib/licenses/OpenSSL.txt"
}

# libngtcp2 and libngtcp2_crypto_ossl alone, on the OpenSSL just built: no examples, no nghttp3, no jemalloc.
build_ngtcp2() {
  get "https://github.com/ngtcp2/ngtcp2/releases/download/v$ngtcp2/ngtcp2-$ngtcp2.tar.xz" ngtcp2.txz "$ngtcp2_sha256"
  tar -xJf ngtcp2.txz
  (cd "ngtcp2-$ngtcp2" && PKG_CONFIG_PATH="$work/prefix/lib/pkgconfig" OPENSSL_CFLAGS="-I$work/prefix/include" \
    OPENSSL_LIBS="-L$work/prefix/lib -lssl -lcrypto" ./configure --prefix="$work/prefix" --enable-lib-only \
    --with-openssl --without-libnghttp3 --without-libev --without-jemalloc --disable-static > /dev/null &&
    make -j"$jobs" install > /dev/null)
  cp "ngtcp2-$ngtcp2/COPYING" "$lib/licenses/ngtcp2.txt"
}

# zlib for gzip and deflate, by its own configure: libz.so.1, libz.1.dylib. On Windows by its win32/Makefile.gcc, whose
# zlib1.dll is lib/libz.dll, a name c.Open("z") asks for.
build_zlib() {
  get "https://github.com/madler/zlib/releases/download/v$zlib/zlib-$zlib.tar.gz" zlib.tgz "$zlib_sha256"
  tar -xzf zlib.tgz
  case "$system" in
    windows-*) make -C "zlib-$zlib" -f win32/Makefile.gcc -j"$jobs" zlib1.dll > /dev/null ;;
    *) (cd "zlib-$zlib" && ./configure --shared --prefix="$work/prefix" > /dev/null && make -j"$jobs" install > /dev/null) ;;
  esac
  cp "zlib-$zlib/LICENSE" "$lib/licenses/zlib.txt"
}

# brotli's three libraries, common, dec and enc, the last two needing the first: built as its CMakeLists.txt builds them
# shared (each part's sources, BROTLI_SHARED_COMPILATION and BROTLI<PART>_SHARED_COMPILATION, which export its API, the
# ABI's major version 1 in its name), by the compiler alone, since CMake is in none of the release's shells.
build_brotli() {
  get "https://github.com/google/brotli/archive/refs/tags/v$brotli.tar.gz" brotli.tgz "$brotli_sha256"
  tar -xzf brotli.tgz
  mkdir -p "$work/prefix/lib"
  for part in common dec enc; do
    case "$system" in
      linux-*) file=libbrotli$part.so.1 name=(-Wl,-soname,"$file") ;;
      macos-*) file=libbrotli$part.1.dylib name=(-install_name "$work/prefix/lib/$file") ;;
      windows-*) file=libbrotli$part.dll name=() ;;
    esac
    # The library common needs no other; ${a[@]+...}: the bash 3.2 of macOS calls an empty array unbound under set -u.
    common=()
    [ "$part" = common ] || common=("$work/prefix/lib/$(echo "$file" | sed "s/$part/common/")")
    "${CC:-cc}" -O2 -fPIC -shared -I"brotli-$brotli/c/include" -DBROTLI_SHARED_COMPILATION \
      -DBROTLI"$(echo "$part" | tr a-z A-Z)"_SHARED_COMPILATION "brotli-$brotli/c/$part"/*.c ${common[@]+"${common[@]}"} \
      ${name[@]+"${name[@]}"} ${LDFLAGS:-} -lm -o "$work/prefix/lib/$file"
  done
  cp "brotli-$brotli/LICENSE" "$lib/licenses/brotli.txt"
}

# zstd's library by its lib/Makefile: libzstd.so.1, libzstd.1.dylib, and on Windows dll/libzstd.dll, with no threads
# of its own there (the Makefile adds -pthread elsewhere only), so that it needs no libwinpthread. Its licence of the
# two it offers: BSD.
build_zstd() {
  get "https://github.com/facebook/zstd/releases/download/v$zstd/zstd-$zstd.tar.gz" zstd.tgz "$zstd_sha256"
  tar -xzf zstd.tgz
  make -C "zstd-$zstd/lib" -j"$jobs" libzstd > /dev/null
  mkdir -p "$work/prefix/lib"
  case "$system" in
    linux-*) cp -L "zstd-$zstd/lib/libzstd.so.1" "$work/prefix/lib/" ;;
    macos-*) cp -L "zstd-$zstd/lib/libzstd.1.dylib" "$work/prefix/lib/" ;;
    windows-*) cp "zstd-$zstd/lib/dll/libzstd.dll" "$work/prefix/lib/" ;;
  esac
  cp "zstd-$zstd/LICENSE" "$lib/licenses/zstd.txt"
}

# libvips with every library it uses inside it: JPEG (mozjpeg), PNG, WebP, AVIF (libheif with aom), GIF, TIFF, SVG
# (librsvg), its fonts (fontconfig, FreeType, HarfBuzz, Pango) and colour (lcms2); no loader std/image keeps blocked
# (ImageMagick, PDF, OpenSlide) is even in it. Named libvips.so.42 and libvips.42.dylib, the name of libvips' C API,
# which it holds whole: the names std/image asks for (src/image/vips.ml). Its licenses: the table of its README.
# The soname of a library made shorter where its string lies, nothing else of the file moved: the patchelf of Ubuntu
# 22.04 (0.14.3) rebuilt sharp's libvips around its new soname and broke its start (a crash in its init, at dlopen). The
# soname is how the tests on Linux find it, by name, before the runner's own libvips 8.12. File, name.
soname_in_place() {
  python3 -I - "$1" "$2" << 'PY'
import struct, sys
path, new = sys.argv[1], sys.argv[2].encode()
b = bytearray(open(path, "rb").read())
assert b[:4] == b"\x7fELF" and b[4] == 2 and b[5] == 1, "not a 64-bit little-endian ELF"
phoff, = struct.unpack_from("<Q", b, 32)
size, count = struct.unpack_from("<HH", b, 54)
heads = [struct.unpack_from("<IIQQQQQQ", b, phoff + k * size) for k in range(count)]
def at(vaddr):  # the file offset of an address, by the PT_LOAD that holds it
    for kind, _, offset, start, _, length, _, _ in heads:
        if kind == 1 and start <= vaddr < start + length:
            return offset + vaddr - start
    sys.exit("no segment holds %#x" % vaddr)
dynamic = next(h for h in heads if h[0] == 2)
tags = {}
for k in range(dynamic[5] // 16):
    tag, value = struct.unpack_from("<qQ", b, dynamic[2] + 16 * k)
    if tag == 0:
        break
    tags[tag] = value
start = at(tags[5]) + tags[14]  # DT_STRTAB, DT_SONAME
old = bytes(b[start:b.index(0, start)])
if len(new) > len(old):
    sys.exit("%s is longer than %s" % (new.decode(), old.decode()))
# The rest of the old string stays: another name may end on it.
b[start:start + len(new) + 1] = new + b"\0"
open(path, "wb").write(b)
print("soname", old.decode(), "->", new.decode())
PY
}

get_vips() {  # npm's name of the system, sha256, file in the package, file in lib/
  get "https://registry.npmjs.org/@img/sharp-libvips-$1/-/sharp-libvips-$1-$vips_package.tgz" vips.tgz "$2"
  mkdir vips
  tar -xzf vips.tgz -C vips
  cp "vips/package/lib/$3" "$lib/$4"
  cp vips/package/README.md "$lib/licenses/libvips.md"
}

case "$system" in
  linux-x86_64)
    build_openblas
    build_sodium
    build_openssl linux-x86_64 --openssldir=/etc/ssl
    build_ngtcp2
    build_zlib
    build_brotli
    build_zstd
    for name in libsodium.so.26 libssl.so.3 libcrypto.so.3 libngtcp2.so.16 libngtcp2_crypto_ossl.so.0 libz.so.1 \
      libbrotlicommon.so.1 libbrotlidec.so.1 libbrotlienc.so.1 libzstd.so.1; do
      cp -L "$work/prefix/lib/$name" "$lib/"
    done
    # Without their symbols: 6.7 MB for libcrypto, 1.2 for libssl, 371 KB for libngtcp2, 52 for its crypto (x86-64).
    strip --strip-unneeded "$lib/libssl.so.3" "$lib/libcrypto.so.3" "$lib/libngtcp2.so.16" "$lib/libngtcp2_crypto_ossl.so.0" \
      "$lib/libz.so.1" "$lib/libbrotlicommon.so.1" "$lib/libbrotlidec.so.1" "$lib/libbrotlienc.so.1" "$lib/libzstd.so.1"
    build_sqlite libsqlite3.so.0 -Wl,-soname,libsqlite3.so.0
    get_vips linux-x64 "$vips_linux_sha256" "libvips-cpp.so.$vips" libvips.so.42
    soname_in_place "$lib/libvips.so.42" libvips.so.42
    # A library finds the others beside it.
    for f in "$lib"/*.so*; do patchelf --set-rpath '$ORIGIN' "$f"; done
    ;;
  macos-arm64)
    build_sodium
    build_openssl darwin64-arm64-cc --openssldir=/etc/ssl
    build_ngtcp2
    build_zlib
    build_brotli
    build_zstd
    build_sqlite libsqlite3.0.dylib -Wl,-install_name,@loader_path/libsqlite3.0.dylib
    get_vips darwin-arm64 "$vips_macos_sha256" "libvips-cpp.$vips.dylib" libvips.42.dylib
    for name in libsodium.26.dylib libssl.3.dylib libcrypto.3.dylib libngtcp2.16.dylib libngtcp2_crypto_ossl.0.dylib \
      libz.1.dylib libbrotlicommon.1.dylib libbrotlidec.1.dylib libbrotlienc.1.dylib libzstd.1.dylib; do
      cp -L "$work/prefix/lib/$name" "$lib/"
    done
    # Each one names itself, and the others it needs, as beside it: their build folder is gone on the user's machine.
    for f in "$lib"/*.dylib; do
      [ "$(basename "$f")" = libsqlite3.0.dylib ] && { codesign --force --sign - "$f"; continue; }
      install_name_tool -id "@loader_path/$(basename "$f")" "$f"
      otool -L "$f" | awk 'NR > 1 { print $1 }' | grep "^$work/prefix/" | while read -r dep; do
        install_name_tool -change "$dep" "@loader_path/$(basename "$dep")" "$f"
      done
      codesign --force --sign - "$f"
    done
    ;;
  windows-x86_64)
    get "https://github.com/OpenMathLib/OpenBLAS/releases/download/v$openblas/OpenBLAS-$openblas-x64.zip" openblas.zip "$openblas_win_sha256"
    unzip -q openblas.zip -d openblas
    cp openblas/bin/libopenblas.dll "$lib/"
    cp openblas/LICENSE "$lib/licenses/OpenBLAS.txt" 2> /dev/null || true
    # libsodium and OpenSSL built here as on macOS, by the compiler of MSYS2 for UCRT64, in whose shell release.yml runs
    # this script on Windows; libgcc goes inside them, so that they need no DLL of that compiler on the user's machine.
    export LDFLAGS=-static-libgcc
    build_sodium
    cp "$work/prefix/bin/libsodium-26.dll" "$lib/libsodium.dll"
    build_openssl mingw64
    cp "$work/prefix/bin/libssl-3-x64.dll" "$work/prefix/bin/libcrypto-3-x64.dll" "$lib/"
    CC=gcc build_zlib
    cp "zlib-$zlib/zlib1.dll" "$lib/libz.dll"
    CC=gcc build_brotli
    CC=gcc build_zstd
    cp "$work/prefix/lib/libbrotlicommon.dll" "$work/prefix/lib/libbrotlidec.dll" "$work/prefix/lib/libbrotlienc.dll" \
      "$work/prefix/lib/libzstd.dll" "$lib/"
    get_sqlite "sqlite-dll-win-x64-$sqlite.zip" "$sqlite_dll_sha3"
    unzip -q "sqlite-dll-win-x64-$sqlite.zip" -d sqlite
    cp sqlite/sqlite3.dll "$lib/"
    # Each DLL needs only the others of lib/ and those of Windows itself, never one that only the build machine holds: on a
    # user's machine it would not load. Windows names its DLLs in any case of letters.
    system32=$(cygpath -u "$SYSTEMROOT")/System32
    for f in "$lib"/*.dll; do
      for dll in $(objdump -p "$f" | awk '/DLL Name/ { print $3 }'); do
        case "${dll,,}" in api-ms-win-* | ext-ms-win-*) continue ;; esac
        ls "$lib" "$system32" 2> /dev/null | grep -qixF "$dll" || { echo "$(basename "$f") needs $dll, which Windows lacks." >&2; exit 1; }
      done
    done
    ;;
  *)
    echo "No libraries for $system." >&2
    exit 2
    ;;
esac
cp "$root/LICENSE" "$lib/licenses/Cesia.txt"
# MIR is in the JIT's plugin, lib/cesia_jit.cmxs: its licence goes with it.
cp "$root/src/sys/mir/LICENSE" "$lib/licenses/MIR.txt"
cd "$root"
rm -rf "$work"
ls "$lib"
