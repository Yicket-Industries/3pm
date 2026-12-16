#ifndef THREEPM_INSTALL_H
#define THREEPM_INSTALL_H
#include <stddef.h>
typedef struct {
 const char *name,*version,*archive,*sha256,*build_system;
} InstallItem;
int threepm_execute(const InstallItem *p,size_t count,const char *prefix,int fetch_only,int yes);
#endif
