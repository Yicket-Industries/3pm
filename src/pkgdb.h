#ifndef THREEPM_PKGDB_H
#define THREEPM_PKGDB_H
#include "install.h"
int threepm_commit_stage(const char *stage, const char *prefix, const InstallItem *p);
int threepm_installed_list(const char *prefix);
int threepm_remove(const char *prefix, const char *name, int yes);
#endif
