#ifndef THREEPM_REGISTRY_H
#define THREEPM_REGISTRY_H
/* Read-only catalog CLI: zero network operations and no package execution. */
int threepm_registry_supports_metadata(const char *path, const char *source);
int threepm_registry_command(const char *path, const char *command, int argc, char **argv);
#endif
