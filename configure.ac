AC_PREREQ([2.69])
AC_INIT([3PM], [0.2.0.0], [https://github.com/Yicket-Industries/3pm/issues])
AC_CONFIG_SRCDIR([src/threepm.c])
AC_CONFIG_AUX_DIR([build-aux])
AM_INIT_AUTOMAKE([foreign subdir-objects])
AC_PREFIX_DEFAULT([/usr])
AC_PROG_CC
AC_PROG_INSTALL
AC_PATH_PROG([WGET], [wget])
AS_IF([test -z "$WGET"], [AC_MSG_ERROR([GNU Wget is required for HTTPS metadata queries and probes])])
AC_ARG_WITH([openssl-wget],
 [AS_HELP_STRING([--with-openssl-wget], [require Wget compiled with OpenSSL support])],
 [], [with_openssl_wget=no])
AS_IF([test "x$with_openssl_wget" = xyes], [
 AC_MSG_CHECKING([whether Wget is built with OpenSSL])
 AS_IF(["$WGET" --version 2>/dev/null | grep -i 'ssl/openssl' >/dev/null],
   [AC_MSG_RESULT([yes])],
   [AC_MSG_RESULT([no]); AC_MSG_ERROR([GNU Wget with OpenSSL backend required])])
])
AC_CHECK_HEADERS([stdio.h stdlib.h string.h unistd.h])
AC_CHECK_FUNCS([getline fork pipe])

AC_ARG_ENABLE([debug], [AS_HELP_STRING([--enable-debug], [compile with debug symbols and -O0])], [], [enable_debug=no])
AC_ARG_ENABLE([optimization], [AS_HELP_STRING([--disable-optimization], [disable automatic -O2])], [], [enable_optimization=yes])
AC_ARG_ENABLE([werror], [AS_HELP_STRING([--enable-werror], [treat warnings as errors])], [], [enable_werror=no])
AC_ARG_ENABLE([hardening], [AS_HELP_STRING([--enable-hardening], [enable stack protector and fortify])], [], [enable_hardening=no])
AC_ARG_ENABLE([lto], [AS_HELP_STRING([--enable-lto], [enable link-time optimization])], [], [enable_lto=no])
AC_ARG_ENABLE([sanitizer], [AS_HELP_STRING([--enable-sanitizer=LIST], [address, undefined, or address,undefined])], [], [enable_sanitizer=no])
AC_ARG_ENABLE([tests], [AS_HELP_STRING([--disable-tests], [skip the project test suite])], [], [enable_tests=yes])
AM_CONDITIONAL([RUN_TESTS], [test "x$enable_tests" = xyes])

AS_IF([test "x$enable_debug" = xyes], [CFLAGS="$CFLAGS -O0 -g3"], [AS_IF([test "x$enable_optimization" = xyes], [CFLAGS="$CFLAGS -O2"])])
AS_IF([test "x$enable_werror" = xyes], [CFLAGS="$CFLAGS -Werror"])
AS_IF([test "x$enable_hardening" = xyes], [CFLAGS="$CFLAGS -fstack-protector-strong -D_FORTIFY_SOURCE=2"])
AS_IF([test "x$enable_lto" = xyes], [CFLAGS="$CFLAGS -flto"; LDFLAGS="$LDFLAGS -flto"])
AS_CASE([$enable_sanitizer],
 [no], [],
 [address|undefined|address,undefined], [CFLAGS="$CFLAGS -fsanitize=$enable_sanitizer -fno-omit-frame-pointer"; LDFLAGS="$LDFLAGS -fsanitize=$enable_sanitizer"],
 [AC_MSG_ERROR([unsupported sanitizer: $enable_sanitizer])])

dnl The numeric version comes from AC_INIT; suffix from the Git branch at configure time.
AC_ARG_WITH([release-branch],
 [AS_HELP_STRING([--with-release-branch=NAME], [version suffix (Git branch or source)])],
 [THREEPM_BRANCH=$withval],
 [THREEPM_BRANCH=source
  AS_IF([test -e "$srcdir/.git"], [
   AS_IF([command -v git >/dev/null 2>&1], [
    detected_branch=`git -C "$srcdir" symbolic-ref --quiet --short HEAD 2>/dev/null || :`
    AS_IF([test -n "$detected_branch"], [THREEPM_BRANCH=$detected_branch])
   ])
  ])
 ])
AS_CASE([$THREEPM_BRANCH],
 [main|experimental|development|alpha|nightly|beta|linux-spc|macos-spc|mac-ci|wintest|source], [],
 [AC_MSG_ERROR([unsupported release branch: $THREEPM_BRANCH])])
AC_SUBST([THREEPM_BRANCH])
AC_MSG_NOTICE([3PM version: $PACKAGE_VERSION.$THREEPM_BRANCH])
AC_CONFIG_FILES([Makefile])
AC_OUTPUT
