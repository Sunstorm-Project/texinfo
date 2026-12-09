PKG_CODE="SSTtxinf"
VERSION="7.3"
URL="https://ftpmirror.gnu.org/gnu/texinfo/texinfo-7.3.tar.xz"
SHA256="51f74eb0f51cfa9873b85264dfdd5d46e8957ec95b88f0fb762f63d9e164c72e"

# texinfo is primarily Perl scripts.  Cross-compile to produce SPARC
# install-info binary; Perl scripts are architecture-independent.
build_texinfo() {
    banner "Building: texinfo ${VERSION}"
    local dest="${STAGING}/texinfo"
    rm -rf "$dest" "${WORK}/texinfo-${VERSION}"

    download "${URL}" "${SOURCES}/texinfo-${VERSION}.tar.xz"
    verify_sha256 "${SOURCES}/texinfo-${VERSION}.tar.xz" "${SHA256}"
    cd "$WORK" && tar xf "${SOURCES}/texinfo-${VERSION}.tar.xz"

    cd "${WORK}/texinfo-${VERSION}"
    log "  Configuring texinfo (cross-compile)..."

    # Load shared SST autoconf cache as env vars.  texinfo doesn't use
    # std_cross_build, so call source_sst_cache directly.
    source_sst_cache

    # texinfo's configure.ac detects cross-compilation and runs a second
    # `configure` inside a `tools/` subdirectory with `--build=$build
    # --host=$build` to produce host-side build utilities — notably
    # `tools/info/makedoc`, which the cross main make invokes to
    # generate info/funs.h and info/doc.c.  That sub-configure runs
    # under `env -i CC=$BUILD_CC AR=$BUILD_AR RANLIB=$BUILD_RANLIB PATH=$PATH`,
    # so the only knobs we can turn are those exported here.
    local host_cc host_ar host_ranlib
    host_cc=$(command -v cc 2>/dev/null || command -v gcc)
    host_ar=$(command -v ar)
    host_ranlib=$(command -v ranlib)
    export BUILD_CC="${host_cc}"
    export BUILD_AR="${host_ar}"
    export BUILD_RANLIB="${host_ranlib}"

    ./configure \
        --host="${TARGET}" \
        --build="${BUILD}" \
        --prefix="${PREFIX}" \
        --disable-nls \
        CC="${CC}" \
        CFLAGS="${COMMON_CFLAGS} ${COMMON_CPPFLAGS}" \
        LDFLAGS="${COMMON_LDFLAGS}" \
        LIBS="${COMMON_LIBS}" \
        > "${LOGS}/texinfo-configure.log" 2>&1 \
    || { log "  Configure FAILED. Last 50 lines:"; tail -50 "${LOGS}/texinfo-configure.log"; return 1; }

    # UPSTREAM GAP (texinfo 7.3): the tools-only sub-configure gates the
    # `info` subdir behind `HAVE_TERMLIBS` (Makefile.am:52-62).  Our Linux
    # build container ships libncursesw6/libtinfo6 runtimes but NOT the
    # `-dev` symlinks, so the sub-configure's `AC_CHECK_LIB(tgetent, ...)`
    # probes all fail and `info` is dropped from tools SUBDIRS (am__append_2
    # never fires).  That means `tools/info/makedoc` never gets built —
    # and the cross main make then dies in info/ trying to run
    #   ../tools/info/makedoc ./session-cmd.c ...
    # to generate info/funs.h + info/doc.c.
    #
    # Two-step fix: (1) let the normal tools-only make build everything
    # it's willing to build (gnulib/lib, install-info, tta, util);
    # (2) then explicitly `make -C tools/info makedoc` — the
    # tools/info/Makefile already exists (config.status creates it
    # regardless of HAVE_TERMLIBS) and knows how to compile makedoc.c
    # against the tools-side libgnu.a.  makedoc itself doesn't need
    # termcap/ncurses — that's only the ginfo binary in the same dir,
    # which HAVE_TERMLIBS gates for good reason.  We build only
    # makedoc and skip ginfo in the tools tree.
    log "  Building native tools (gnulib/lib, install-info, tta, util)..."
    logged_make "${LOGS}/texinfo-tools-make.log" -C tools -j"${NPROC}" \
        || { log "  tools/ make FAILED. Last 50 lines:"; tail -50 "${LOGS}/texinfo-tools-make.log"; return 1; }
    [ -f tools/gnulib/lib/libgnu.a ] \
        || { log "  tools/gnulib/lib/libgnu.a missing after tools make"; return 1; }

    log "  Building tools/info/makedoc natively (host-side pre-pass)..."
    logged_make "${LOGS}/texinfo-tools-makedoc.log" -C tools/info makedoc \
        || { log "  tools/info/makedoc make FAILED. Last 50 lines:"; tail -50 "${LOGS}/texinfo-tools-makedoc.log"; return 1; }
    [ -x tools/info/makedoc ] \
        || { log "  tools/info/makedoc missing after make"; return 1; }

    log "  Building texinfo (main, cross-compile)..."
    logged_make "${LOGS}/texinfo-make.log" -j"${NPROC}"

    log "  Installing texinfo..."
    logged_make "${LOGS}/texinfo-install.log" install DESTDIR="${dest}"

    # Configure found the build host's Perl. On Solaris, SSTperl owns
    # the interpreter under the Sunstorm prefix.
    local script
    for script in texi2any pod2texi; do
        sed -i "1s|^#!.*[ /]perl$|#!${PREFIX}/bin/perl|" "${dest}${PREFIX}/bin/${script}" || return 1
        test "$(head -n 1 "${dest}${PREFIX}/bin/${script}")" = "#!${PREFIX}/bin/perl" || return 1
    done

    pkg_staging "${PKG_CODE}" "${VERSION}" "${dest}" "${PACKAGES_DIR}/texinfo"
}
