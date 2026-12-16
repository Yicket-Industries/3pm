#include "sha256.h"
#include "registry.h"
#include "remote.h"
#include "install.h"
#include "pkgdb.h"
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef THREEPM_DRAFT_SCRIPT
#error "THREEPM_DRAFT_SCRIPT must be defined by Autotools"
#endif
#ifndef THREEPM_BUILD_VERSION
#error "THREEPM_BUILD_VERSION must be provided by the build system"
#endif
#define MAX_PACKAGES 512
#define MAX_DEPENDENCIES 64
#define MAX_VALUE 1024
#define MAX_NAME 128
#define MAX_LINE 4096
#define PATH_SIZE 4096

typedef struct {
  char name[MAX_NAME], version[MAX_NAME], recipe_repo[MAX_NAME];
  char source_repo[MAX_NAME], origin[MAX_VALUE], archive[MAX_VALUE], hash[65];
  char build_system[MAX_NAME], recipe_hash[65], path[PATH_SIZE];
  char binary_url[MAX_VALUE], binary_hash[65], binary_os[MAX_NAME], binary_arch[MAX_NAME];
  int revision, runtime_count, build_count, configure_arg_count, review_state;
  char configure_args[MAX_DEPENDENCIES][MAX_NAME];
  char runtime[MAX_DEPENDENCIES][MAX_NAME], build[MAX_DEPENDENCIES][MAX_NAME];
  int state;
} Package;
static Package packages[MAX_PACKAGES];
static int package_count, ordered[MAX_PACKAGES], ordered_count;
static char error_message[2048];

static int fail(const char *fmt, ...) {
  va_list ap; va_start(ap,fmt);
  vsnprintf(error_message,sizeof(error_message),fmt,ap);
  va_end(ap);return -1;
}
static char *trim(char *p) {
  while(isspace((unsigned char)*p))p++;
  size_t n=strlen(p);
  while(n && isspace((unsigned char)p[n-1]))p[--n]=0;
  return p;
}
static int valid_name(const char *p) {
  if(!p[0] || !isalnum((unsigned char)p[0]))return 0;
  for(;*p;p++)if(!isalnum((unsigned char)*p) && !strchr("._+-",*p))return 0;
  return 1;
}
static int put(char *dest,size_t size,const char *src,const char *field) {
  if(strlen(src)>=size)return fail("%s is too long",field);
  strcpy(dest,src);return 0;
}
static int quoted(const char *src,char *out,size_t size) {
  if(*src!='\"')return fail("expected quoted TOML string");
  src++;size_t n=0;
  while(*src && *src!='\"') {
    unsigned char c=(unsigned char)*src++;
    if(c=='\\'){
      c=(unsigned char)*src++;
      if(c=='n')c='\n';else if(c=='t')c='\t';
      else if(c!='\\'&&c!='\"')return fail("unsupported TOML escape");
    }
    if(c<32 && c!='\t')return fail("control character in string");
    if(n+1>=size)return fail("TOML string too long");
    out[n++]=(char)c;
  }
  if(*src!='\"')return fail("unterminated TOML string");
  src++;src=trim((char *)src);
  if(*src && *src!='#')return fail("unexpected content after TOML string");
  out[n]=0;return 0;
}
static int flag_array(const char *text,char values[MAX_DEPENDENCIES][MAX_NAME],int *count) {
  char copy[MAX_LINE];
  if(put(copy,sizeof(copy),text,"configure_args")<0)return -1;
  char *p=trim(copy);
  if(*p++!='[')return fail("expected configure_args array");
  *count=0;
  for(;;) {
    p=trim(p);
    if(*p==']'){
      p=trim(p+1);
      return (!*p||*p=='#')?0:fail("unexpected configure_args suffix");
    }
    if(*p!='"'||*count==MAX_DEPENDENCIES)return fail("invalid configure_args array");
    char *end=++p;
    while(*end&&*end!='"'){
      if(*end=='\\')return fail("configure_args escapes unsupported");
      end++;
    }
    if(!*end)return fail("unterminated configure_args flag");
    *end=0;
    if(strncmp(p,"--",2)!=0||strlen(p)>=MAX_NAME)return fail("invalid configure argument");
    for(const unsigned char *c=(const unsigned char *)p;*c;c++)
      if(!(isalnum(*c)||*c=='-'||*c=='_'||*c=='='||*c=='.'||*c=='/'))
        return fail("invalid configure argument");
    if(put(values[*count],MAX_NAME,p,"configure argument")<0)return -1;
    (*count)++;p=trim(end+1);
    if(*p==','){p++;continue;}
    if(*p!=']')return fail("invalid configure_args separator");
  }
}
static int array(const char *text,char values[MAX_DEPENDENCIES][MAX_NAME],int *count) {
  char copy[MAX_LINE];
  if(put(copy,sizeof(copy),text,"array")<0)return -1;
  char *p=trim(copy);
  if(*p++!='[')return fail("expected TOML array");
  *count=0;
  for(;;) {
    p=trim(p);
    if(*p==']') {
      p=trim(p+1);
      if(*p && *p!='#')return fail("unexpected content after array");
      return 0;
    }
    if(*p!='\"' || *count==MAX_DEPENDENCIES)return fail("invalid dependency array");
    char *end=++p;
    while(*end && *end!='\"') {if(*end=='\\')return fail("escapes unsupported in dependency names");end++;}
    if(*end!='\"')return fail("unterminated dependency");
    *end=0;
    if(!valid_name(p))return fail("invalid dependency name: %s",p);
    if(put(values[*count],MAX_NAME,p,"dependency")<0)return -1;
    (*count)++;p=trim(end+1);
    if(*p==','){p++;continue;}
    if(*p!=']')return fail("expected comma or array end");
  }
}
static int url_ok(const char *p) {
  if(strncmp(p,"https://",8)!=0)return 0;
  const char *host=p+8;
  if(!*host || *host=='/' || strchr(host,'@'))return 0;
  for(const char *x=host;*x;x++)if(isspace((unsigned char)*x)|| (unsigned char)*x<32)return 0;
  return 1;
}
static int hash_ok(const char *p) {
  if(strlen(p)!=64)return 0;
  for(;*p;p++)if(!isxdigit((unsigned char)*p))return 0;
  return 1;
}
static int read_recipe(const char *path,Package *p) {
  FILE *f=fopen(path,"r");if(!f)return fail("cannot read %s: %s",path,strerror(errno));
  memset(p,0,sizeof(*p));
  if(put(p->path,sizeof(p->path),path,"path")<0){fclose(f);return -1;}
  char section[64]="",buffer[MAX_LINE];int line=0,result=0;
  while(fgets(buffer,sizeof(buffer),f)) {
    line++;
    if(!strchr(buffer,'\n') && !feof(f)){result=fail("%s:%d: line too long",path,line);break;}
    char *s=trim(buffer);
    if(!*s||*s=='#')continue;
    if(*s=='['){
      char *end=strchr(s,']');
      if(!end){result=fail("%s:%d: invalid section",path,line);break;}
      *end=0;
      if(put(section,sizeof(section),s+1,"section")<0){result=-1;break;}
      char *rest=trim(end+1);
      if(*rest && *rest!='#'){result=fail("%s:%d: invalid section suffix",path,line);break;}
      if(strcmp(section,"package") && strcmp(section,"recipe") && strcmp(section,"source") &&
         strcmp(section,"dependencies") && strcmp(section,"build") && strcmp(section,"binary")){
        result=fail("%s:%d: unsupported section: %s",path,line,section);break;
      }
      continue;
    }
    char *eq=strchr(s,'=');
    if(!eq){result=fail("%s:%d: expected key=value",path,line);break;}
    *eq=0;char *key=trim(s),*value=trim(eq+1);
    char v[MAX_VALUE];char *dst=NULL;size_t capacity=0;
    if(!strcmp(section,"package")){
      if(!strcmp(key,"name")){dst=p->name;capacity=sizeof(p->name);}
      else if(!strcmp(key,"version")){dst=p->version;capacity=sizeof(p->version);}
    }else if(!strcmp(section,"recipe")){
      if(!strcmp(key,"repository")){dst=p->recipe_repo;capacity=sizeof(p->recipe_repo);}
      else if(!strcmp(key,"reviewed")){
        char *end=trim(value);
        if(!strncmp(end,"true",4) && (!end[4] || end[4]=='#'))p->review_state=1;
        else if(!strncmp(end,"false",5) && (!end[5] || end[5]=='#'))p->review_state=-1;
        else {result=fail("invalid recipe.reviewed boolean");break;}
        continue;
      }
      else if(!strcmp(key,"revision")) {
        char *end;errno=0;long n=strtol(value,&end,10);
        end=trim(end);
        if(errno || (*end && *end!='#') || n<1 || n>1000000){result=fail("invalid recipe revision");break;}
        p->revision=(int)n;continue;
      }
    }else if(!strcmp(section,"source")){
      if(!strcmp(key,"repository")){dst=p->source_repo;capacity=sizeof(p->source_repo);}
      else if(!strcmp(key,"origin")){dst=p->origin;capacity=sizeof(p->origin);}
      else if(!strcmp(key,"archive")){dst=p->archive;capacity=sizeof(p->archive);}
      else if(!strcmp(key,"sha256")){dst=p->hash;capacity=sizeof(p->hash);}
    }else if(!strcmp(section,"binary")){
      if(!strcmp(key,"url")){dst=p->binary_url;capacity=sizeof(p->binary_url);}
      else if(!strcmp(key,"sha256")){dst=p->binary_hash;capacity=sizeof(p->binary_hash);}
      else if(!strcmp(key,"os")){dst=p->binary_os;capacity=sizeof(p->binary_os);}
      else if(!strcmp(key,"arch")){dst=p->binary_arch;capacity=sizeof(p->binary_arch);}
    }else if(!strcmp(section,"dependencies")){
      if(!strcmp(key,"runtime"))result=array(value,p->runtime,&p->runtime_count);
      else if(!strcmp(key,"build"))result=array(value,p->build,&p->build_count);
      else result=fail("unknown dependencies key: %s",key);
      if(result<0)break;
      continue;
    }else if(!strcmp(section,"build")){
      if(!strcmp(key,"system")){dst=p->build_system;capacity=sizeof(p->build_system);}
      else if(!strcmp(key,"configure_args")){
        result=flag_array(value,p->configure_args,&p->configure_arg_count);
        if(result<0)break;
        continue;
      }
    }
    if(!dst){result=fail("%s:%d: unknown key: %s.%s",path,line,section,key);break;}
    if(quoted(value,v,sizeof(v))<0||put(dst,capacity,v,key)<0){result=-1;break;}
  }
  if(ferror(f))result=fail("read error: %s",path);
  fclose(f);
  if(result<0)return -1;
  if(!valid_name(p->name)||!p->version[0]||!valid_name(p->recipe_repo)||
     !valid_name(p->source_repo)||!p->revision||!url_ok(p->origin)||
     !url_ok(p->archive)||!hash_ok(p->hash))return fail("invalid or missing provenance in %s",path);
  if(!p->build_system[0])strcpy(p->build_system,"manual");
  if(strcmp(p->build_system,"manual")&&strcmp(p->build_system,"autotools")&&
     strcmp(p->build_system,"cmake")&&strcmp(p->build_system,"meson")&&
     strcmp(p->build_system,"cargo")&&strcmp(p->build_system,"make"))return fail("unsupported build system: %s",p->build_system);
  if(p->binary_url[0]||p->binary_hash[0]||p->binary_os[0]||p->binary_arch[0]){
    if(!url_ok(p->binary_url)||!hash_ok(p->binary_hash)||
       !valid_name(p->binary_os)||!valid_name(p->binary_arch))
      return fail("invalid binary provenance in %s",path);
    for(int i=0;i<64;i++)p->binary_hash[i]=(char)tolower((unsigned char)p->binary_hash[i]);
  }
  for(int i=0;i<p->configure_arg_count;i++){
    const char *arg=p->configure_args[i];
    if(strncmp(arg,"--",2)!=0||strlen(arg)>120)
      return fail("configure argument must start with --");
    for(const char *c=arg;*c;c++)
      if(!(isalnum((unsigned char)*c)||*c=='-'||*c=='_'||*c=='='||*c=='.'||*c=='/'))
        return fail("invalid configure argument");
  }
  for(int i=0;i<64;i++)p->hash[i]=(char)tolower((unsigned char)p->hash[i]);
  if(sha256_file(path,p->recipe_hash)<0)return fail("cannot hash recipe %s",path);
  return 0;
}
static int ending(const char *name,const char *suffix) {
  size_t n=strlen(name),m=strlen(suffix);
  return n>=m && strcmp(name+n-m,suffix)==0;
}
static int load_catalog(const char *directory) {
  DIR *d=opendir(directory);
  if(!d)return fail("cannot open recipes directory %s: %s",directory,strerror(errno));
  struct dirent *e;int result=0;
  while((e=readdir(d))) {
    if(!ending(e->d_name,".toml"))continue;
    if(package_count>=MAX_PACKAGES){result=fail("too many recipes");break;}
    char path[PATH_SIZE];
    int n=snprintf(path,sizeof(path),"%s/%s",directory,e->d_name);
    if(n<0||(size_t)n>=sizeof(path)){result=fail("recipe path too long");break;}
    struct stat info;
    if(lstat(path,&info)!=0 || !S_ISREG(info.st_mode)){result=fail("recipe must be a regular file: %s",path);break;}
    Package *p=&packages[package_count];
    if(read_recipe(path,p)<0){result=-1;break;}
    for(int i=0;i<package_count;i++)if(!strcmp(packages[i].name,p->name)){
      result=fail("duplicate package: %s",p->name);break;
    }
    if(result<0)break;
    package_count++;
  }
  closedir(d);return result;
}
static int compare_packages(const void *a,const void *b){
  return strcmp(((const Package *)a)->name,((const Package *)b)->name);
}
static int lookup(const char *name){
  for(int i=0;i<package_count;i++)if(!strcmp(packages[i].name,name))return i;
  return -1;
}
static int visit(int index) {
  Package *p=&packages[index];
  if(p->state==1)return fail("dependency cycle involving %s",p->name);
  if(p->state==2)return 0;
  p->state=1;
  for(int kind=0;kind<2;kind++) {
    int count=kind?p->build_count:p->runtime_count;
    for(int i=0;i<count;i++){
      const char *name=kind?p->build[i]:p->runtime[i];
      int next=lookup(name);
      if(next<0)return fail("missing dependency %s (needed by %s)",name,p->name);
      if(visit(next)<0)return -1;
    }
  }
  p->state=2;ordered[ordered_count++]=index;return 0;
}
static void json(const char *s){
  putchar('"');
  for(const unsigned char *p=(const unsigned char *)s;*p;p++) {
    unsigned char c=*p;
    if(c=='"'||c=='\\'){putchar('\\');putchar(c);}
    else if(c=='\n')fputs("\\n",stdout);
    else if(c=='\r')fputs("\\r",stdout);
    else if(c=='\t')fputs("\\t",stdout);
    else if(c<32)printf("\\u%04x",c);
    else putchar(c);
  }
  putchar('"');
}
static void string_field(const char *key,const char *value,int comma){
  printf("      \"%s\": ",key);json(value);printf("%s\n",comma?",":"");
}
static void print_array(const char *key,char values[MAX_DEPENDENCIES][MAX_NAME],int count,int comma){
  printf("      \"%s\": [",key);
  for(int i=0;i<count;i++){if(i)fputs(", ",stdout);json(values[i]);}
  printf("]%s\n",comma?",":"");
}
static void help(void) {
  puts("3PM | Verified source builds");
  puts("Usage: 3pm [--recipes DIR] [--prefix DIR | --system] [--yes] <command> [args]");
  puts("  list                 Show locally registered packages");
  puts("  installed            List packages installed by 3PM");
  puts("  remove NAME          Remove tracked package (blocks reverse dependencies)");
  puts("  search TEXT          Search package names");
  puts("  source NAME          Show provenance for a package");
  puts("  plan NAME [...]      Print dependency-ordered JSON dry-run plan\n  fetch NAME [...]     Download and verify source archives\n  install NAME [...]   Build and install packages in dependency order");
  puts("  verify NAME FILE     Verify source archive SHA-256");
  puts("  repos [linux|macos|--validate] List and validate 50 registered sources");
  puts("  repo SOURCE_ID       Show source provenance and adapter status");
  puts("  probe SOURCE_ID|all  Check HTTPS reachability (not adapter status)");
  puts("  query SOURCE PACKAGE Query live upstream package metadata over HTTPS");
  puts("  version, --version   Print full five-part build version");
  puts("  draft SOURCE NAME [--output-dir DIR]  Generate a pinned, untrusted recipe draft");
  puts("  resolve SOURCE NAME       Discover metadata and inspect build prerequisites");
  puts("  install --from SOURCE NAME  Generate a draft; approval required before installing");
  puts("Default install prefix: ~/.local/3pm; --system uses /usr/local (requires root).");
}
int main(int argc,char **argv) {
  const char *directory=getenv("THREEPM_RECIPES");
  if(!directory||!*directory){
    directory="./examples";
#ifdef THREEPM_DEFAULT_RECIPES
    struct stat default_recipes_stat;
    if(stat(directory,&default_recipes_stat)!=0 || !S_ISDIR(default_recipes_stat.st_mode))
      directory=THREEPM_DEFAULT_RECIPES;
#endif
  }
  const char *sources_path=NULL;
  const char *prefix=NULL;
  int yes=0,verbose=0,source_only=0,system_install=0;
  int pos=1;
  while(pos<argc){
    if(!strcmp(argv[pos],"--yes")){yes=1;pos++;continue;}
    if(!strcmp(argv[pos],"--verbose")){verbose=1;pos++;continue;}
    if(!strcmp(argv[pos],"--source-only")){source_only=1;pos++;continue;}
    if(!strcmp(argv[pos],"--system")){system_install=1;pos++;continue;}
    if(strcmp(argv[pos],"--recipes")&&strcmp(argv[pos],"--sources")&&
       strcmp(argv[pos],"--prefix"))break;
    if(pos+1>=argc){fputs("3pm: missing option value\n",stderr);return 2;}
    if(!strcmp(argv[pos],"--recipes"))directory=argv[pos+1];
    else if(!strcmp(argv[pos],"--sources"))sources_path=argv[pos+1];
    else prefix=argv[pos+1];
    pos+=2;
  }
  if(system_install){
    if(prefix&&strcmp(prefix,"/usr/local")){
      fputs("3pm: --system cannot be combined with a different --prefix\n",stderr);return 2;
    }
    prefix="/usr/local";
    if(geteuid()!=0){
      fputs("3pm: --system requires root; use a user prefix without root\n",stderr);return 2;
    }
  }
  if(pos>=argc||!strcmp(argv[pos],"--help")||!strcmp(argv[pos],"help")){help();return 0;}
  const char *cmd=argv[pos++];
  if(!strcmp(cmd,"version")||!strcmp(cmd,"--version")){printf("3pm %s\n",THREEPM_BUILD_VERSION);return 0;}
  if(!strcmp(cmd,"draft")||!strcmp(cmd,"resolve")||
     (!strcmp(cmd,"install") && pos<argc && !strcmp(argv[pos],"--from"))){
    int offset=(!strcmp(cmd,"install"))?1:0;
    if(argc-pos-offset!=2 && !(argc-pos-offset==4 && !strcmp(argv[pos+offset+2],"--output-dir"))){
      fputs("Usage: 3pm draft SOURCE PACKAGE [--output-dir DIR]\n"
            "       3pm resolve SOURCE PACKAGE [--output-dir DIR]\n"
            "       3pm install --from SOURCE PACKAGE [--output-dir DIR]\n",stderr);
      return 2;
    }
    const char *script=THREEPM_DRAFT_SCRIPT;
    struct stat script_info;
    if(stat(script,&script_info)!=0 || !S_ISREG(script_info.st_mode)){
      script="./tools/auto-recipe.py";
      if(stat(script,&script_info)!=0 || !S_ISREG(script_info.st_mode)){
        fputs("3pm: recipe generator not installed\n",stderr);return 1;
      }
    }
    if(argc-pos-offset==4){
      if(sources_path)
        execlp("python3","python3",script,argv[pos+offset],argv[pos+offset+1],
               "--output-dir",argv[pos+offset+3],"--sources",sources_path,(char *)NULL);
      else
        execlp("python3","python3",script,argv[pos+offset],argv[pos+offset+1],
               "--output-dir",argv[pos+offset+3],(char *)NULL);
    }else{
      if(sources_path)
        execlp("python3","python3",script,argv[pos+offset],argv[pos+offset+1],
               "--sources",sources_path,(char *)NULL);
      else
        execlp("python3","python3",script,argv[pos+offset],argv[pos+offset+1],(char *)NULL);
    }
    perror("3pm: python3");return 127;
  }
  if(!strcmp(cmd,"installed")||!strcmp(cmd,"remove")){
    char destination[PATH_SIZE];
    if(!prefix){
      const char *home=getenv("HOME");
      if(!home||home[0]!='/'){fputs("3pm: HOME must be an absolute path\n",stderr);return 2;}
      if(snprintf(destination,sizeof(destination),"%s/.local/3pm",home)>=(int)sizeof(destination))return 2;
      prefix=destination;
    }
    if(!strcmp(cmd,"installed"))return argc==pos?threepm_installed_list(prefix):2;
    if(argc-pos!=1){fputs("Usage: 3pm remove NAME\n",stderr);return 2;}
    return threepm_remove(prefix,argv[pos],yes);
  }
  if(!strcmp(cmd,"repos") || !strcmp(cmd,"repo") || !strcmp(cmd,"probe"))
    return threepm_registry_command(sources_path,cmd,argc-pos,argv+pos);
  if(!strcmp(cmd,"query")){
    if(argc-pos!=2){fputs("Usage: 3pm query SOURCE PACKAGE\n",stderr);return 2;}
    return threepm_remote_query(sources_path,argv[pos],argv[pos+1]);
  }
  if(load_catalog(directory)<0){fprintf(stderr,"3pm: %s\n",error_message);return 1;}
  qsort(packages,(size_t)package_count,sizeof(Package),compare_packages);
  if(!strcmp(cmd,"list")){
    for(int i=0;i<package_count;i++)printf("%-18s %-12s recipe:%s source:%s\n",packages[i].name,packages[i].version,packages[i].recipe_repo,packages[i].source_repo);
    return 0;
  }
  if(!strcmp(cmd,"search")){
    if(pos>=argc){fputs("3pm: search needs a term\n",stderr);return 2;}
    for(int i=0;i<package_count;i++)if(strstr(packages[i].name,argv[pos]))printf("%s %s\n",packages[i].name,packages[i].version);
    return 0;
  }
  if(!strcmp(cmd,"source")){
    if(pos>=argc){fputs("3pm: source needs a package name\n",stderr);return 2;}
    int i=lookup(argv[pos]);
    if(i<0){fprintf(stderr,"3pm: unknown package: %s\n",argv[pos]);return 1;}
    Package *p=&packages[i];
    printf("Package: %s %s\nRecipe registry: %s\nRecipe revision: %d\nRecipe SHA-256: %s\nSource registry: %s\nUpstream: %s\nArchive: %s\nSource SHA-256: %s\n",p->name,p->version,p->recipe_repo,p->revision,p->recipe_hash,p->source_repo,p->origin,p->archive,p->hash);
    return 0;
  }
  if(!strcmp(cmd,"verify")){
    if(pos+1>=argc){fputs("3pm: verify needs PACKAGE FILE\n",stderr);return 2;}
    int i=lookup(argv[pos]);if(i<0){fprintf(stderr,"3pm: unknown package: %s\n",argv[pos]);return 1;}
    char actual[65];if(sha256_file(argv[pos+1],actual)<0){fprintf(stderr,"3pm: cannot read: %s\n",argv[pos+1]);return 1;}
    int match=!strcmp(actual,packages[i].hash);
    printf("%s: %s\nExpected: %s\nActual:   %s\n",packages[i].name,match?"verified":"HASH MISMATCH",packages[i].hash,actual);
    return match?0:1;
  }
  if(!strcmp(cmd,"install")||!strcmp(cmd,"plan")||!strcmp(cmd,"fetch")){
    if(pos>=argc){fputs("3pm: install needs one or more package names\n",stderr);return 2;}
    for(int i=pos;i<argc;i++){
      if(!valid_name(argv[i])){fprintf(stderr,"3pm: invalid package name: %s\n",argv[i]);return 2;}
      int index=lookup(argv[i]);
      if(index<0){fprintf(stderr,"3pm: unknown package: %s\n",argv[i]);return 1;}
      if(visit(index)<0){fprintf(stderr,"3pm: %s\n",error_message);return 1;}
    }
    if(!strcmp(cmd,"install")){
      for(int k=0;k<ordered_count;k++){
        Package *p=&packages[ordered[k]];
        if(p->review_state<0){
          fprintf(stderr,"3pm: %s is an unreviewed generated recipe; inspect its analysis, resolve dependencies, and set recipe.reviewed = true before installation\n",p->name);
          return 1;
        }
      }
    }
    if(strcmp(cmd,"plan")){
      char destination[PATH_SIZE];
      if(!prefix){
        const char *home=getenv("HOME");
        if(!home||home[0]!='/'){fputs("3pm: HOME must be an absolute path\n",stderr);return 2;}
        if(snprintf(destination,sizeof(destination),"%s/.local/3pm",home)>=(int)sizeof(destination))return 2;
        prefix=destination;
      }
      InstallItem *items=calloc((size_t)ordered_count,sizeof(*items));
      if(!items){perror("3pm: calloc");return 1;}
      for(int i=0;i<ordered_count;i++){
        Package *p=&packages[ordered[i]];
        items[i]=(InstallItem){p->name,p->version,p->archive,p->hash,p->build_system,p->recipe_hash,
          p->binary_url,p->binary_hash,p->binary_os,p->binary_arch,
          p->configure_args,p->configure_arg_count,p->runtime,p->runtime_count};
      }
      int status=threepm_execute(items,(size_t)ordered_count,prefix,!strcmp(cmd,"fetch"),yes,verbose,source_only);
      free(items);return status;
    }
    puts("{\n  \"mode\": \"dry-run\",\n  \"action\": \"install\",\n  \"install_enabled\": false,\n  \"packages\": [");
    for(int i=0;i<ordered_count;i++){
      Package *p=&packages[ordered[i]];
      puts("    {");
      string_field("name",p->name,1);
      string_field("version",p->version,1);
      string_field("recipe_repository",p->recipe_repo,1);
      printf("      \"recipe_revision\": %d,\n",p->revision);
      string_field("recipe_sha256",p->recipe_hash,1);
      string_field("source_repository",p->source_repo,1);
      string_field("source_origin",p->origin,1);
      string_field("source_archive",p->archive,1);
      string_field("source_sha256",p->hash,1);
      print_array("dependencies",p->runtime,p->runtime_count,1);
      print_array("build_dependencies",p->build,p->build_count,0);
      printf("    }%s\n",i+1==ordered_count?"":",");
    }
    puts("  ]\n}");return 0;
  }
  fprintf(stderr,"3pm: unknown command: %s\n",cmd);help();return 2;
}
