#ifndef THREEPM_INSTALL_H
#define THREEPM_INSTALL_H
#include <stddef.h>
typedef struct {
 const char *name,*version,*archive,*sha256,*build_system,*recipe_hash;
 const char *binary_url,*binary_hash,*binary_os,*binary_arch;
 const char (*configure_args)[128];
 int configure_arg_count;
 const char (*runtime_deps)[128];
 int runtime_count;
} InstallItem;
int threepm_execute(const InstallItem *p,size_t count,const char *prefix,int fetch_only,int yes,int verbose,int source_only);
#endif
