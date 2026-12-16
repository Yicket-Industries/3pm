#define _POSIX_C_SOURCE 200809L
#include "install.h"
#include "sha256.h"
#include "pkgdb.h"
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
#include <time.h>
#include <sys/utsname.h>
#include <signal.h>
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
static const char *active_stage;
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
 struct utsname host;
 if(uname(&host)==0&&!strcmp(host.sysname,"Linux"))
  snprintf(val,sizeof(val),"-L%s/lib -L%s/lib64 -Wl,-rpath,%s/lib -Wl,-rpath,%s/lib64%s%s",
   active_prefix,active_prefix,active_prefix,active_prefix,old?" ":"",old?old:"");
 else
  snprintf(val,sizeof(val),"-L%s/lib -L%s/lib64%s%s",
   active_prefix,active_prefix,old?" ":"",old?old:"");
 setenv("LDFLAGS",val,1);
 old=getenv("CMAKE_PREFIX_PATH");
 snprintf(val,sizeof(val),"%s%s%s",active_prefix,old?":":"",old?old:"");
 setenv("CMAKE_PREFIX_PATH",val,1);
}
static int show_verbose=0;
static const char *progress_file=NULL;
static const char *phase="working";
static const char *progress_name="package";
static char logfile[MAXPATH];
static double now_seconds(void){
 struct timespec t={0};
 clock_gettime(CLOCK_MONOTONIC,&t);
 return (double)t.tv_sec+(double)t.tv_nsec/1e9;
}
static long long content_length(const char *file){
 FILE *f=fopen(file,"r");
 if(!f)return -1;
 char line[1024];long long bytes=-1;
 while(fgets(line,sizeof(line),f)){
  const char *p=strstr(line,"Length:");
  if(p){long long n=atoll(p+7);if(n>0)bytes=n;}
  p=strstr(line,"Content-Length:");
  if(p){long long n=atoll(p+15);if(n>0)bytes=n;}
 }
 fclose(f);return bytes;
}
static void bar(double spent){
 if(show_verbose || !isatty(STDERR_FILENO))return;
 if(progress_file){
  struct stat st;long long size=0;
  if(stat(progress_file,&st)==0 && st.st_size>=0)size=st.st_size;
  long long total=content_length(logfile);
  double rate=spent>0?(double)size/1048576.0/spent:0;
  if(total>0){
   double pct=100.0*(double)size/(double)total;
   if(pct>100)pct=100;
   int filled=(int)(pct/5.0);
   char cells[21];
   for(int i=0;i<20;i++)cells[i]=i<filled?'#':'-';
   cells[20]=0;
   double eta=(rate>0&&size<total)?((double)(total-size)/1048576.0/rate):0;
   fprintf(stderr,"\r[3PM] %-11s %-12s [%s] %5.1f%% %.1f/%.1f MiB %.1f MiB/s ETA %.0fs elapsed %.0fs  ",
     phase,progress_name,cells,pct,(double)size/1048576.0,(double)total/1048576.0,rate,eta,spent);
  }else
   fprintf(stderr,"\r[3PM] %-11s %-12s %.1f MiB %.1f MiB/s elapsed %.0fs (size unknown)   ",
     phase,progress_name,(double)size/1048576.0,rate,spent);
 }else{
  fprintf(stderr,"\r[3PM] %-11s %-12s elapsed %.0fs (build progress indeterminate)     ",
          phase,progress_name,spent);
 }
 fflush(stderr);
}
static void print_log_tail(void){
 FILE *f=fopen(logfile,"r");if(!f)return;
 char *lines[12]={0};char line[2048];size_t pos=0;
 while(fgets(line,sizeof(line),f)){
  free(lines[pos]);
  lines[pos]=strdup(line);
  pos=(pos+1)%12;
 }
 fclose(f);
 fprintf(stderr,"\n[3PM] Last build log lines (%s):\n",logfile);
 for(size_t i=0;i<12;i++){
  size_t at=(pos+i)%12;
  if(lines[at])fputs(lines[at],stderr);
  free(lines[at]);
 }
}
static int run(const char *cwd,const char *program,char *const args[]){
 double start=now_seconds();
 pid_t pid=fork();if(pid<0)return fail("fork failed");
 if(pid==0){
  if(cwd&&chdir(cwd)<0){perror("3pm chdir");_exit(126);}
  if(cwd)configure_build_environment();
  if(active_stage)setenv("DESTDIR",active_stage,1);
  if(!show_verbose){
   int fd=open(logfile,O_WRONLY|O_CREAT|O_TRUNC,0600);
   if(fd<0)_exit(126);
   if(dup2(fd,STDOUT_FILENO)<0||dup2(fd,STDERR_FILENO)<0)_exit(126);
   close(fd);
  }
  execvp(program,args);perror(program);_exit(127);
 }
 int status=0;pid_t w=-1;
 for(;;){
  w=waitpid(pid,&status,WNOHANG);
  if(w==pid)break;
  if(w<0){if(errno==EINTR)continue;break;}
  bar(now_seconds()-start);
  struct timespec interval={0,250000000L};
  nanosleep(&interval,NULL);
 }
 if(!show_verbose&&isatty(STDERR_FILENO))fputc('\n',stderr);
 if(w<0||!WIFEXITED(status)||WEXITSTATUS(status)!=0){
  fprintf(stderr,"[3PM] %s failed (exit %d)\n",program,
          w<0?128:WIFEXITED(status)?WEXITSTATUS(status):128);
  if(!show_verbose)print_log_tail();
  return 1;
 }
 if(!show_verbose&&!isatty(STDERR_FILENO))
  fprintf(stderr,"[3PM] %-11s %s completed in %.1fs\n",phase,progress_name,now_seconds()-start);
 return 0;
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
 /* Refuse absolute and traversing member names, including binary packages. */
 int names[2];if(pipe(names)<0)return fail("archive name pipe failed");
 pid=fork();
 if(pid<0){close(names[0]);close(names[1]);return fail("archive name fork failed");}
 if(pid==0){
  close(names[0]);if(dup2(names[1],STDOUT_FILENO)<0)_exit(127);close(names[1]);
  execlp("tar","tar","-tzf",archive,(char *)NULL);_exit(127);
 }
 close(names[1]);f=fdopen(names[0],"r");
 if(!f){close(names[0]);return fail("archive names stream failed");}
 line=NULL;cap=0;bad=0;count=0;
 while((n=getline(&line,&cap,f))>=0){
  count++;
  if(count>100000){bad=1;break;}
  if(n>0&&line[n-1]=='\n')line[n-1]=0;
  const char *p=line;
  while(p[0]=='.'&&p[1]=='/')p+=2;
  if(!*p||*p=='/'||strchr(p,'\\')||strchr(p,'\r')){bad=1;break;}
  for(const char *q=p;*q;){
   const char *end=strchr(q,'/');
   size_t segment=end?(size_t)(end-q):strlen(q);
   if(segment==2&&q[0]=='.'&&q[1]=='.'){bad=1;break;}
   q=end?end+1:q+segment;
  }
  if(bad)break;
 }
 free(line);fclose(f);
 do{pid=waitpid(pid,&status,0);}while(pid<0&&errno==EINTR);
 if(bad||pid<0||!WIFEXITED(status)||WEXITSTATUS(status)!=0)
  return fail("unsafe archive member path");
 return 0;
}
static int host_matches(const InstallItem *p){
 if(!p->binary_url||!p->binary_url[0]||!p->binary_hash||!p->binary_hash[0])return 0;
 struct utsname u;
 if(uname(&u)!=0)return 0;
 const char *os=!strcmp(u.sysname,"Darwin")?"macos":!strcmp(u.sysname,"Linux")?"linux":"unknown";
 const char *arch=!strcmp(u.machine,"arm64")?"aarch64":u.machine;
 return !strcmp(os,p->binary_os)&&!strcmp(arch,p->binary_arch);
}
static int download(const InstallItem *p,const char *cache,char *output,int binary){
 char name[300],part[MAXPATH],digest[65];
 const char *url=binary?p->binary_url:p->archive;
 const char *expected=binary?p->binary_hash:p->sha256;
 if(!valid(p->name)||!valid(p->version)||!expected||strlen(expected)!=64)
  return fail("invalid package identity or SHA-256");
 if(!url||strncmp(url,"https://",8)!=0||strchr(url+8,'@'))
  return fail("archive must be HTTPS without embedded credentials");
 if(binary){
  if(snprintf(name,sizeof(name),"%s-%s-bin-%s-%s.tar.gz",
       p->name,p->version,p->binary_os,p->binary_arch)>=(int)sizeof(name))
   return fail("binary cache name too long");
 }else if(snprintf(name,sizeof(name),"%s-%s.tar.gz",p->name,p->version)>=(int)sizeof(name))
   return fail("cache name too long");
 if(path(output,MAXPATH,cache,name)<0||
    snprintf(part,sizeof(part),"%s.part",output)>=(int)sizeof(part))
  return fail("cache path too long");
 if(sha256_file(output,digest)==0&&!strcmp(digest,expected)){
  fprintf(stderr,"[3PM] CACHE        %s (verified)\n",p->name);return 0;
 }
 unlink(output);unlink(part);
 fprintf(stderr,"[3PM] DOWNLOADING  %s %s%s\n",p->name,p->version,binary?" (binary)":" (source)");
 progress_name=p->name;phase="downloading";progress_file=part;
 char *const args[]={"wget","--https-only","--max-redirect=3",
  "--connect-timeout=10","--timeout=30","--tries=3","--server-response",
  "--user-agent=3pm/0.2 (+https://github.com/Yicket-Industries/3pm)",
  "--output-document",part,"--",(char *)url,NULL};
 int status=run(NULL,"wget",args);
 progress_file=NULL;
 if(status){unlink(part);return 1;}
 struct stat st;
 if(lstat(part,&st)<0||!S_ISREG(st.st_mode)||st.st_size>536870912){
  unlink(part);return fail("download invalid or exceeds 512 MiB");
 }
 if(sha256_file(part,digest)<0||strcmp(digest,expected)){
  unlink(part);return fail("SHA-256 mismatch; refusing to install");
 }
 if(rename(part,output)<0){unlink(part);return fail("cannot commit verified cache file");}
 fprintf(stderr,"[3PM] VERIFIED     %s (SHA-256)\n",p->name);
 return 0;
}
static void hash_text(const char *text,char hex[65]){
 Sha256 sha;unsigned char digest[32];
 sha256_init(&sha);sha256_update(&sha,text,strlen(text));
 sha256_final(&sha,digest);sha256_hex(digest,hex);
}
static int receipt_path(char *result,const char *prefix,const InstallItem *p){
 char dir[MAXPATH];if(path(dir,sizeof(dir),prefix,"share/3pm/receipts")<0)return -1;
 return path(result,MAXPATH,dir,p->name);
}
static int installed(const InstallItem *p,const char *prefix){
 char receipt[MAXPATH],key[65];
 if(receipt_path(receipt,prefix,p)<0||!p->recipe_hash)return 0;
 hash_text(prefix,key);
 FILE *f=fopen(receipt,"r");if(!f)return 0;
 char version[128]={0},recipe[65]={0},dest[65]={0};
 int valid_record=fscanf(f,"%127s %64s %64s",version,recipe,dest)==3;
 fclose(f);
 return valid_record&&!strcmp(version,p->version)&&
        !strcmp(recipe,p->recipe_hash)&&!strcmp(dest,key);
}
static int mark_installed(const InstallItem *p,const char *prefix){
 char receipt[MAXPATH],dir[MAXPATH],tmp[MAXPATH],key[65];
 if(receipt_path(receipt,prefix,p)<0||
    path(dir,sizeof(dir),prefix,"share/3pm/receipts")<0||
    mkdir_p(dir)<0||
    snprintf(tmp,sizeof(tmp),"%s.tmp",receipt)>=(int)sizeof(tmp))
  return fail("cannot write package receipt");
 hash_text(prefix,key);
 int fd=open(tmp,O_WRONLY|O_CREAT|O_TRUNC,0600);
 if(fd<0)return fail("cannot create package receipt");
 FILE *f=fdopen(fd,"w");
 if(!f){close(fd);unlink(tmp);return fail("receipt stream failed");}
 int ok=fprintf(f,"%s %s %s\n",p->version,p->recipe_hash,key)>0&&fflush(f)==0;
 if(fclose(f)!=0)ok=0;
 if(!ok||rename(tmp,receipt)<0){unlink(tmp);return fail("receipt update failed");}
 return 0;
}
static int install_binary(const InstallItem *p,const char *archive,const char *prefix,const char *stage){
 if(archive_check(archive))return 1;
 char stageprefix[MAXPATH];
 if(snprintf(stageprefix,sizeof(stageprefix),"%s%s",stage,prefix)>=(int)sizeof(stageprefix)||
    mkdir_p(stageprefix)<0)return fail("cannot create binary staging prefix");
 fprintf(stderr,"[3PM] BINARY       %s (%s/%s)\n",p->name,p->binary_os,p->binary_arch);
 char *const args[]={"tar","-xzf",(char *)archive,"-C",stageprefix,
  NULL};
 progress_file=NULL;phase="installing";progress_name=p->name;
 return run(NULL,"tar",args);
}

/* A reusable compiled worktree is valid only for the same source, recipe,
 * prefix, platform and recorded build environment. This is not a
 * relocatable binary package and does not override recipe pinning. */
static void build_key(const InstallItem *p,const char *prefix,char hex[65]){
 Sha256 h;unsigned char bytes[32];struct utsname u;
 sha256_init(&h);
 const char *pieces[]={p->name,p->version,p->sha256,p->recipe_hash,
   p->build_system,prefix,getenv("CC"),getenv("CFLAGS"),
   getenv("CPPFLAGS"),getenv("LDFLAGS"),getenv("CXX"),getenv("CXXFLAGS")};
 for(size_t i=0;i<sizeof(pieces)/sizeof(*pieces);i++){
  const char *v=pieces[i]?pieces[i]:"";
  sha256_update(&h,v,strlen(v)+1);
 }
 if(uname(&u)==0){
  sha256_update(&h,u.sysname,strlen(u.sysname)+1);
  sha256_update(&h,u.machine,strlen(u.machine)+1);
 }
 for(int k=0;k<p->configure_arg_count;k++)
  sha256_update(&h,p->configure_args[k],strlen(p->configure_args[k])+1);
 sha256_final(&h,bytes);sha256_hex(bytes,hex);
}
static int cached_tree(const char *src,const char *digest){
 char stamp[MAXPATH],found[80];struct stat st;
 if(path(stamp,sizeof(stamp),src,".3pm-build-ok")<0||
    lstat(src,&st)!=0||!S_ISDIR(st.st_mode)||
    lstat(stamp,&st)!=0||!S_ISREG(st.st_mode))return 0;
 FILE *f=fopen(stamp,"r");if(!f)return 0;
 int ok=fgets(found,sizeof(found),f)!=NULL;fclose(f);
 return ok&&strlen(found)==65&&found[64]=='\n'&&!strncmp(found,digest,64);
}
static void remember_tree(const char *src,const char *cache,const char *digest){
 char stamp[MAXPATH];struct stat st;
 if(path(stamp,sizeof(stamp),src,".3pm-build-ok")<0)return;
 int fd=open(stamp,O_WRONLY|O_CREAT|O_EXCL,0600);
 if(fd<0)return;
 char line[70];
 int n=snprintf(line,sizeof(line),"%s\n",digest);
 int ok=n==65&&write(fd,line,(size_t)n)==n;
 if(close(fd)<0)ok=0;
 if(!ok){unlink(stamp);return;}
 if(lstat(cache,&st)==0)return; /* Never replace another worktree. */
 if(rename(src,cache)==0)
   fprintf(stderr,"[3PM] BUILD-CACHE  saved compiled worktree\n");
}

static int build(const InstallItem *p,const char *archive,const char *work,const char *prefix,int recovery){
 char src[MAXPATH],name[300],opt[MAXPATH],cache[MAXPATH],digest[65];
 if(!valid(p->name)||!valid(p->version))return fail("invalid build identity");
 build_key(p,prefix,digest);
 if(snprintf(name,sizeof(name),"%s-%s-%.24s",p->name,p->version,digest)>=(int)sizeof(name)||
    path(cache,sizeof(cache),work,name)<0)return fail("build cache path too long");
 int reused=!recovery&&cached_tree(cache,digest);
 if(reused){
  if(snprintf(src,sizeof(src),"%s",cache)>=(int)sizeof(src))return fail("cache path too long");
  fprintf(stderr,"[3PM] BUILD-CACHE  %s %s (reusing compiled worktree)\n",p->name,p->version);
 }else{
  if(snprintf(name,sizeof(name),"%s-%s",p->name,p->version)>=(int)sizeof(name)||
     path(src,sizeof(src),work,name)<0)return fail("build path too long");
  if(strlen(src)+8>=sizeof(src))return fail("build path too long");
  strcat(src,"-XXXXXX");
  if(!mkdtemp(src))return fail("cannot allocate fresh build directory");
  if(archive_check(archive))return 1;
  fprintf(stderr,"[3PM] EXTRACTING   %s\n",p->name);
  char *const tarargs[]={"tar","--extract","--gzip","--file",(char *)archive,
    "--directory",src,"--strip-components=1",NULL};
  if(run(NULL,"tar",tarargs))return 1;
 }
 fprintf(stderr,"[3PM] BUILDING     %s (%s)\n",p->name,p->build_system);
 phase="compiling";progress_name=p->name;progress_file=NULL;
 if(!strcmp(p->build_system,"autotools")){
  char configure[MAXPATH];if(path(configure,sizeof(configure),src,"configure")<0)return fail("configure path too long");
  if(access(configure,X_OK)<0)return fail("source archive has no executable configure");
  if(snprintf(opt,sizeof(opt),"--prefix=%s",prefix)>=(int)sizeof(opt))return fail("prefix too long");
  char *conf[70]={0};int n=0;
  conf[n++]=configure;conf[n++]=opt;
  for(int k=0;k<p->configure_arg_count && n<68;k++)
    conf[n++]=(char *)p->configure_args[k];
  if(recovery)conf[n++]="--without-cxx";
  conf[n]=NULL;
  char *const make[]={"make",NULL};
  char *const install[]={"make","install",NULL};
  phase="configuring";progress_name=p->name;progress_file=NULL;
  int status=0;
  if(!reused){status=run(src,configure,conf);
    if(!status){phase="compiling";status=run(src,"make",make);}}
  if(status){
    if(!recovery&&!strcmp(p->name,"ncurses")&&p->configure_arg_count==0){
      fprintf(stderr,"[3PM] RECOVER      ncurses: retry without optional C++ bindings\n");
      return build(p,archive,work,prefix,1);
    }
    return 1;
  }
  fprintf(stderr,"[3PM] INSTALLING   %s\n",p->name);
  phase="installing";
  status=run(src,"make",install);
  if(!status&&!reused)remember_tree(src,cache,digest);
  return status;
 }
 if(!strcmp(p->build_system,"make")){
  if(snprintf(opt,sizeof(opt),"PREFIX=%s",prefix)>=(int)sizeof(opt))return fail("prefix too long");
  char *const make[]={"make",NULL};
  char *const install[]={"make","install",opt,NULL};
  if(!reused&&run(src,"make",make))return 1;
  fprintf(stderr,"[3PM] INSTALLING   %s\n",p->name);
  int status=run(src,"make",install);
  if(!status&&!reused)remember_tree(src,cache,digest);
  return status;
 }
 if(!strcmp(p->build_system,"cmake")){
  char dir[MAXPATH];if(path(dir,sizeof(dir),src,".3pm-build")<0)return fail("build path too long");
  if(snprintf(opt,sizeof(opt),"-DCMAKE_INSTALL_PREFIX=%s",prefix)>=(int)sizeof(opt))return fail("prefix too long");
  char *const config[]={"cmake","-S",src,"-B",dir,opt,NULL};
  char *const compile[]={"cmake","--build",dir,NULL};
  char *const install[]={"cmake","--install",dir,NULL};
  if(!reused&&(run(src,"cmake",config)||run(src,"cmake",compile)))return 1;
  fprintf(stderr,"[3PM] INSTALLING   %s\n",p->name);
  int status=run(src,"cmake",install);
  if(!status&&!reused)remember_tree(src,cache,digest);
  return status;
 }
 if(!strcmp(p->build_system,"meson")){
  char dir[MAXPATH];if(path(dir,sizeof(dir),src,".3pm-build")<0)return fail("build path too long");
  char *const config[]={"meson","setup",dir,src,"--prefix",(char *)prefix,NULL};
  char *const compile[]={"meson","compile","-C",dir,NULL};
  char *const install[]={"meson","install","-C",dir,NULL};
  if(!reused&&(run(src,"meson",config)||run(src,"meson",compile)))return 1;
  fprintf(stderr,"[3PM] INSTALLING   %s\n",p->name);
  int status=run(src,"meson",install);
  if(!status&&!reused)remember_tree(src,cache,digest);
  return status;
 }
 if(!strcmp(p->build_system,"cargo")){
  char *const compile[]={"cargo","build","--release","--locked",NULL};
  char *const install[]={"cargo","install","--path",".","--locked","--root",(char *)prefix,NULL};
  if(!reused&&run(src,"cargo",compile))return 1;
  fprintf(stderr,"[3PM] INSTALLING   %s\n",p->name);
  int status=run(src,"cargo",install);
  if(!status&&!reused)remember_tree(src,cache,digest);
  return status;
 }
 return fail("manual build system cannot be automatically installed");
}
int threepm_execute(const InstallItem *items,size_t count,const char *prefix,int fetch_only,int yes,int verbose,int source_only){
 show_verbose=verbose;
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
 double started=now_seconds();
 if(path(cache,sizeof(cache),home,".cache/3pm/archives")<0||
    path(work,sizeof(work),home,".cache/3pm/build")<0||
    mkdir_p(cache)<0||mkdir_p(work)<0)return fail("cannot create cache/build directories");
 if(path(logfile,sizeof(logfile),home,".cache/3pm/last-build.log")<0)return fail("log path too long");
 for(size_t i=0;i<count;i++){
  const InstallItem *p=items+i;
  char file[MAXPATH];
  if(!fetch_only&&installed(p,prefix)){
   fprintf(stderr,"[3PM] SKIP         %s %s (already installed)\n",p->name,p->version);
   continue;
  }
  int binary=!source_only&&host_matches(p);
  if(download(p,cache,file,binary))return 1;
  if(!fetch_only){
   int status;
   char staged[MAXPATH],stageprefix[MAXPATH];
   if(path(staged,sizeof(staged),work,"stage-XXXXXX")<0||!mkdtemp(staged)||
      snprintf(stageprefix,sizeof(stageprefix),"%s%s",staged,prefix)>=(int)sizeof(stageprefix)||
      mkdir_p(stageprefix)<0)return fail("cannot allocate installation staging directory");
   active_prefix=prefix;active_stage=staged;
   if(binary)status=install_binary(p,file,prefix,staged);
   else status=build(p,file,work,prefix,0);
   active_stage=NULL;active_prefix=NULL;
   if(status)return status;
   if(threepm_commit_stage(staged,prefix,p))return 1;
   if(mark_installed(p,prefix))return 1;
  }
 }
 fprintf(stderr,"[3PM] COMPLETE     %zu packages in %.1fs\n",count,now_seconds()-started);
 return 0;
}
