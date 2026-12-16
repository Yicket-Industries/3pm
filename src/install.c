#define _POSIX_C_SOURCE 200809L
#include "install.h"
#include "sha256.h"
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#include <fcntl.h>
#include <dirent.h>
#define MAXPATH 4096
static int fail(const char *msg){fprintf(stderr,"[3PM] ERROR: %s\n",msg);return 1;}
static int path(char *dst,size_t size,const char *a,const char *b){
 int n=snprintf(dst,size,"%s/%s",a,b);return n<0||(size_t)n>=size?-1:0;
}
static int mkdir_p(const char *name){
 char buf[MAXPATH];size_t n=strlen(name);
 if(n==0||n>=sizeof(buf))return -1;
 memcpy(buf,name,n+1);
 for(char *p=buf+1;*p;p++)if(*p=='/'){
  *p=0;if(mkdir(buf,0755)<0&&errno!=EEXIST)return -1;*p='/';
 }
 if(mkdir(buf,0755)<0&&errno!=EEXIST)return -1;
 struct stat st;return stat(buf,&st)==0&&S_ISDIR(st.st_mode)?0:-1;
}
static int valid(const char *s){
 if(!s||!*s||s[0]=='.'||strlen(s)>120)return 0;
 for(const char *p=s;*p;p++)
  if(!((*p>='a'&&*p<='z')||(*p>='A'&&*p<='Z')||
       (*p>='0'&&*p<='9')||*p=='.'||*p=='-'||*p=='_'||*p=='+'))return 0;
 return 1;
}
static const char *active_prefix;
static void configure_build_environment(void){
 if(!active_prefix)return;
 char val[8192];
 const char *old=getenv("PATH");
 snprintf(val,sizeof(val),"%s/bin:%s",active_prefix,old?old:"/usr/bin:/bin");
 setenv("PATH",val,1);
 old=getenv("PKG_CONFIG_PATH");
 snprintf(val,sizeof(val),"%s/lib/pkgconfig:%s/lib64/pkgconfig:%s/share/pkgconfig%s%s",
   active_prefix,active_prefix,active_prefix,old?":":"",old?old:"");
 setenv("PKG_CONFIG_PATH",val,1);
 old=getenv("CPPFLAGS");
 snprintf(val,sizeof(val),"-I%s/include%s%s",active_prefix,old?" ":"",old?old:"");
 setenv("CPPFLAGS",val,1);
 old=getenv("LDFLAGS");
 snprintf(val,sizeof(val),"-L%s/lib -L%s/lib64%s%s",
   active_prefix,active_prefix,old?" ":"",old?old:"");
 setenv("LDFLAGS",val,1);
 old=getenv("CMAKE_PREFIX_PATH");
 snprintf(val,sizeof(val),"%s%s%s",active_prefix,old?":":"",old?old:"");
 setenv("CMAKE_PREFIX_PATH",val,1);
}
static int run(const char *cwd,const char *program,char *const args[]){
 pid_t pid=fork();if(pid<0)return fail("fork failed");
 if(pid==0){
  if(cwd&&chdir(cwd)<0){perror("3pm chdir");_exit(126);}
  if(cwd)configure_build_environment();
  execvp(program,args);perror(program);_exit(127);
 }
 int status=0;pid_t w;
 do{w=waitpid(pid,&status,0);}while(w<0&&errno==EINTR);
 return w<0||!WIFEXITED(status)||WEXITSTATUS(status)!=0?fail("build command failed"):0;
}
static int archive_check(const char *archive){
 /* Reject symlinks, hardlinks, device nodes and other special tar entries. */
 int fd[2];if(pipe(fd)<0)return fail("archive inspection pipe failed");
 pid_t pid=fork();
 if(pid<0){close(fd[0]);close(fd[1]);return fail("archive inspection fork failed");}
 if(pid==0){
  close(fd[0]);dup2(fd[1],STDOUT_FILENO);close(fd[1]);
  execlp("tar","tar","-tvzf",archive,(char *)NULL);_exit(127);
 }
 close(fd[1]);FILE *f=fdopen(fd[0],"r");
 if(!f){close(fd[0]);return fail("archive listing failed");}
 char *line=NULL;size_t cap=0;ssize_t n;int count=0,bad=0;
 while((n=getline(&line,&cap,f))>=0){
  if(n>0){if(line[0]!='-'&&line[0]!='d')bad=1;count++;}
 }
 free(line);fclose(f);
 int status=0;waitpid(pid,&status,0);
 if(bad||!count||!WIFEXITED(status)||WEXITSTATUS(status)!=0)return fail("unsafe or invalid gzip tar archive");
 return 0;
}
static int download(const InstallItem *p,const char *cache,char *output){
 char name[300],part[MAXPATH],digest[65];
 if(!valid(p->name)||!valid(p->version)||strlen(p->sha256)!=64)
  return fail("invalid package identity or SHA-256");
 if(strncmp(p->archive,"https://",8)!=0||strchr(p->archive+8,'@'))
  return fail("archive must be HTTPS without embedded credentials");
 if(snprintf(name,sizeof(name),"%s-%s.tar.gz",p->name,p->version)>=(int)sizeof(name)||
    path(output,MAXPATH,cache,name)<0||
    snprintf(part,sizeof(part),"%s.part",output)>=(int)sizeof(part))
  return fail("cache path too long");
 if(sha256_file(output,digest)==0&&!strcmp(digest,p->sha256)){
  fprintf(stderr,"[3PM] CACHED       %s\n",p->name);return 0;
 }
 unlink(output);unlink(part);
 fprintf(stderr,"[3PM] DOWNLOADING  %s %s\n",p->name,p->version);
 char *const args[]={"wget","--https-only","--max-redirect=3",
  "--connect-timeout=10","--timeout=30","--tries=3",
  "--user-agent=3pm/0.2 (+https://github.com/Yicket-Industries/3pm)",
  "--output-document",part,"--",(char *)p->archive,NULL};
 if(run(NULL,"wget",args)) {unlink(part);return 1;}
 struct stat st;
 if(lstat(part,&st)<0||!S_ISREG(st.st_mode)||st.st_size>536870912){
  unlink(part);return fail("download invalid or exceeds 512 MiB");
 }
 if(sha256_file(part,digest)<0||strcmp(digest,p->sha256)){
  unlink(part);return fail("SHA-256 mismatch; refusing to build");
 }
 if(rename(part,output)<0){unlink(part);return fail("cannot commit verified cache file");}
 fprintf(stderr,"[3PM] VERIFIED     %s (SHA-256)\n",p->name);
 return 0;
}
static int build(const InstallItem *p,const char *archive,const char *work,const char *prefix){
 char src[MAXPATH],name[300],opt[MAXPATH];
 if(snprintf(name,sizeof(name),"%s-%s",p->name,p->version)>=(int)sizeof(name)||
    path(src,sizeof(src),work,name)<0)return fail("build path too long");
 if(strlen(src)+8>=sizeof(src))return fail("build path too long");
  strcat(src,"-XXXXXX");
  if(!mkdtemp(src))return fail("cannot allocate fresh build directory");
 if(archive_check(archive))return 1;
 fprintf(stderr,"[3PM] EXTRACTING   %s\n",p->name);
 char *const tarargs[]={"tar","--extract","--gzip","--file",(char *)archive,
  "--directory",src,"--strip-components=1","--no-same-owner",
  "--no-same-permissions",NULL};
 if(run(NULL,"tar",tarargs))return 1;
 fprintf(stderr,"[3PM] BUILDING     %s (%s)\n",p->name,p->build_system);
 if(!strcmp(p->build_system,"autotools")){
  char configure[MAXPATH];if(path(configure,sizeof(configure),src,"configure")<0)return fail("configure path too long");
  if(access(configure,X_OK)<0)return fail("source archive has no executable configure");
  if(snprintf(opt,sizeof(opt),"--prefix=%s",prefix)>=(int)sizeof(opt))return fail("prefix too long");
  char *const conf[]={configure,opt,NULL};
  char *const make[]={"make",NULL};
  char *const install[]={"make","install",NULL};
  if(run(src,configure,conf)||run(src,"make",make))return 1;
  fprintf(stderr,"[3PM] INSTALLING   %s\n",p->name);
  return run(src,"make",install);
 }
 if(!strcmp(p->build_system,"make")){
  if(snprintf(opt,sizeof(opt),"PREFIX=%s",prefix)>=(int)sizeof(opt))return fail("prefix too long");
  char *const make[]={"make",NULL};
  char *const install[]={"make","install",opt,NULL};
  if(run(src,"make",make))return 1;
  fprintf(stderr,"[3PM] INSTALLING   %s\n",p->name);
  return run(src,"make",install);
 }
 if(!strcmp(p->build_system,"cmake")){
  char dir[MAXPATH];if(path(dir,sizeof(dir),src,".3pm-build")<0)return fail("build path too long");
  if(snprintf(opt,sizeof(opt),"-DCMAKE_INSTALL_PREFIX=%s",prefix)>=(int)sizeof(opt))return fail("prefix too long");
  char *const config[]={"cmake","-S",src,"-B",dir,opt,NULL};
  char *const compile[]={"cmake","--build",dir,NULL};
  char *const install[]={"cmake","--install",dir,NULL};
  if(run(src,"cmake",config)||run(src,"cmake",compile))return 1;
  fprintf(stderr,"[3PM] INSTALLING   %s\n",p->name);
  return run(src,"cmake",install);
 }
 if(!strcmp(p->build_system,"meson")){
  char dir[MAXPATH];if(path(dir,sizeof(dir),src,".3pm-build")<0)return fail("build path too long");
  char *const config[]={"meson","setup",dir,src,"--prefix",(char *)prefix,NULL};
  char *const compile[]={"meson","compile","-C",dir,NULL};
  char *const install[]={"meson","install","-C",dir,NULL};
  if(run(src,"meson",config)||run(src,"meson",compile))return 1;
  fprintf(stderr,"[3PM] INSTALLING   %s\n",p->name);
  return run(src,"meson",install);
 }
 if(!strcmp(p->build_system,"cargo")){
  char *const compile[]={"cargo","build","--release","--locked",NULL};
  char *const install[]={"cargo","install","--path",".","--locked","--root",(char *)prefix,NULL};
  if(run(src,"cargo",compile))return 1;
  fprintf(stderr,"[3PM] INSTALLING   %s\n",p->name);
  return run(src,"cargo",install);
 }
 return fail("manual build system cannot be automatically installed");
}
int threepm_execute(const InstallItem *items,size_t count,const char *prefix,int fetch_only,int yes){
 if(!items||!count||!prefix||prefix[0]!='/')return fail("invalid install plan or absolute prefix");
 if(strlen(prefix)>3000||strchr(prefix,'\n'))return fail("invalid prefix");
 fprintf(stderr,"\n╔══ 3PM / VERIFIED SOURCE BUILDS ══╗\n");
 fprintf(stderr,"[3PM] %s %zu package(s)\n",fetch_only?"FETCH":"INSTALL",count);
 for(size_t i=0;i<count;i++)
  fprintf(stderr,"[3PM] %zu. %s %s [%s]\n",i+1,items[i].name,items[i].version,items[i].build_system);
 if(!fetch_only)fprintf(stderr,"[3PM] Prefix: %s\n",prefix);
 if(!yes){
  if(!isatty(STDIN_FILENO))return fail("interactive confirmation required (explicit --yes for automation)");
  fprintf(stderr,"[3PM] Proceed? [y/N] ");fflush(stderr);
  char answer[16];
  if(!fgets(answer,sizeof(answer),stdin)||(answer[0]!='y'&&answer[0]!='Y'))return fail("cancelled");
 }
 const char *home=getenv("HOME");
 if(!home||home[0]!='/')return fail("HOME must be absolute");
 char cache[MAXPATH],work[MAXPATH];
 if(path(cache,sizeof(cache),home,".cache/3pm/archives")<0||
    path(work,sizeof(work),home,".cache/3pm/build")<0||
    mkdir_p(cache)<0||mkdir_p(work)<0)return fail("cannot create cache/build directories");
 for(size_t i=0;i<count;i++){
  char file[MAXPATH];
  if(download(items+i,cache,file))return 1;
  if(!fetch_only){
   active_prefix=prefix;
   if(build(items+i,file,work,prefix))return 1;
   active_prefix=NULL;
  }
 }
 fprintf(stderr,"[3PM] COMPLETE     %zu packages\n",count);
 return 0;
}
