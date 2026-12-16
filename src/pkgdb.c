#define _POSIX_C_SOURCE 200809L
#include "pkgdb.h"
#include "sha256.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#define PTH 4096
static int error(const char *reason){fprintf(stderr,"[3PM] PACKAGE DB: %s\n",reason);return 1;}
static int join(char *out,size_t max,const char *a,const char *b){
 int n=snprintf(out,max,"%s/%s",a,b);
 return n<0||(size_t)n>=max?-1:0;
}
static int safe_name(const char *s){
 if(!s||!*s||strlen(s)>120||s[0]=='.')return 0;
 for(;*s;s++)if(!( (*s>='a'&&*s<='z')||(*s>='A'&&*s<='Z')||
  (*s>='0'&&*s<='9')||*s=='-'||*s=='_'||*s=='.'||*s=='+'))return 0;
 return 1;
}
static int mkdirs(const char *p){
 char buf[PTH];size_t n=strlen(p);
 if(n<1||n>=sizeof(buf))return -1;
 memcpy(buf,p,n+1);
 for(char *q=buf+1;*q;q++)if(*q=='/'){
  *q=0;
  if(mkdir(buf,0755)<0&&errno!=EEXIST)return -1;
  struct stat st;if(lstat(buf,&st)!=0||!S_ISDIR(st.st_mode))return -1;
  *q='/';
 }
 if(mkdir(buf,0755)<0&&errno!=EEXIST)return -1;
 struct stat st;return lstat(buf,&st)==0&&S_ISDIR(st.st_mode)?0:-1;
}
static int parent(const char *file){
 char buf[PTH];size_t n=strlen(file);
 if(n>=sizeof(buf))return -1;
 memcpy(buf,file,n+1);char *slash=strrchr(buf,'/');
 if(!slash)return -1;
 if(slash==buf){slash[1]=0;return 0;}
 *slash=0;return mkdirs(buf);
}
static int clean_relative(const char *s){
 if(!s||!*s||*s=='/'||strchr(s,'\n')||strchr(s,'\t')||strchr(s,'\r'))return 0;
 const char *part=s;
 for(const char *p=s;;p++)if(*p=='/'||!*p){
  size_t n=(size_t)(p-part);
  if(n==0||(n==1&&part[0]=='.')||(n==2&&part[0]=='.'&&part[1]=='.'))return 0;
  if(!*p)break;
  part=p+1;
 }
 return strncmp(s,"share/3pm/",10)!=0;
}
static int target_hash(const char *p,char digest[65]){
 return sha256_file(p,digest);
}
static int read_link(const char *p,char *dst,size_t cap){
 ssize_t n=readlink(p,dst,cap-1);
 if(n<0||(size_t)n>=cap-1)return -1;
 dst[n]=0;return 0;
}
static int copy_regular(const char *src,const char *dst,mode_t mode){
 int in=open(src,O_RDONLY|O_NOFOLLOW);
 if(in<0)return -1;
 int out=open(dst,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,mode&0777);
 if(out<0){close(in);return -1;}
 char buf[32768];ssize_t n;int ok=1;
 while((n=read(in,buf,sizeof(buf)))>0){
  for(ssize_t k=0;k<n;){ssize_t w=write(out,buf+k,(size_t)(n-k));if(w<=0){ok=0;break;}k+=w;}
  if(!ok)break;
 }
 if(n<0||fchmod(out,mode&0777)!=0)ok=0;
 if(close(out)!=0)ok=0;
 close(in);
 if(!ok){unlink(dst);return -1;}
 return 0;
}
/* mode 0 = preflight, mode 1 = installation. Entries are recorded only
 * after successful writes, so an interrupted installation is detectable. */
static int walk(const char *stage,const char *prefix,const char *relative,FILE *manifest,int mode,int *entries){
 char dir[PTH];
 if(relative[0]){if(join(dir,sizeof(dir),stage,relative)<0)return -1;}
 else if(snprintf(dir,sizeof(dir),"%s",stage)>=(int)sizeof(dir))return -1;
 DIR *dp=opendir(dir);if(!dp)return -1;
 struct dirent *de;int result=0;
 while((de=readdir(dp))){
  if(!strcmp(de->d_name,".")||!strcmp(de->d_name,".."))continue;
  if(strchr(de->d_name,'\n')||strchr(de->d_name,'\t')||strchr(de->d_name,'\r')){result=-1;break;}
  char rel[PTH],src[PTH],dest[PTH];
  if(relative[0]){if(join(rel,sizeof(rel),relative,de->d_name)<0){result=-1;break;}}
  else if(snprintf(rel,sizeof(rel),"%s",de->d_name)>=(int)sizeof(rel)){result=-1;break;}
  if(!clean_relative(rel)||join(src,sizeof(src),stage,rel)<0||
     join(dest,sizeof(dest),prefix,rel)<0){result=-1;break;}
  struct stat st;
  if(lstat(src,&st)!=0){result=-1;break;}
  if(S_ISDIR(st.st_mode)){
   if(mode&&mkdirs(dest)<0){result=-1;break;}
   if(walk(stage,prefix,rel,manifest,mode,entries)<0){result=-1;break;}
  }else if(S_ISREG(st.st_mode)||S_ISLNK(st.st_mode)){
   struct stat existing;
   if(lstat(dest,&existing)==0||errno!=ENOENT){result=-1;break;}
   if(mode){
    if(parent(dest)<0){result=-1;break;}
    char digest[65];
    if(S_ISREG(st.st_mode)){
     if(target_hash(src,digest)<0||copy_regular(src,dest,st.st_mode)<0){result=-1;break;}
     if(fprintf(manifest,"F\t%s\t%s\n",digest,rel)<0){result=-1;break;}
    }else{
     char target[PTH];
     if(read_link(src,target,sizeof(target))<0||target[0]=='/'||
        strchr(target,'\n')||strchr(target,'\t')||
        symlink(target,dest)!=0){result=-1;break;}
     if(fprintf(manifest,"L\t%s\t%s\n",target,rel)<0){result=-1;break;}
    }
   }
   (*entries)++;
  }else{result=-1;break;}
 }
 closedir(dp);return result;
}
static int metadata(char *out,const char *prefix,const char *file){
 char base[PTH];if(join(base,sizeof(base),prefix,"share/3pm/owned")<0)return -1;
 return join(out,PTH,base,file);
}
int threepm_commit_stage(const char *stage,const char *prefix,const InstallItem *p){
 if(!safe_name(p->name))return error("invalid package name");
 char stageprefix[PTH],man[PTH],temp[PTH],file[PTH];
 if(snprintf(stageprefix,sizeof(stageprefix),"%s%s",stage,prefix)>=(int)sizeof(stageprefix)||
    snprintf(file,sizeof(file),"%s.files",p->name)>=(int)sizeof(file)||
    metadata(man,prefix,file)<0)return error("staging path too long");
 struct stat st;
 if(lstat(stageprefix,&st)!=0||!S_ISDIR(st.st_mode))return error("installer ignored DESTDIR; refusing an untracked installation");
 if(lstat(man,&st)==0)return error("package already has a file manifest; refusing overwrite");
 int count=0;
 if(walk(stageprefix,prefix,"",NULL,0,&count)!=0||count==0)return error("staged files are unsafe, conflicting or empty");
 if(parent(man)<0||snprintf(temp,sizeof(temp),"%s.tmp",man)>=(int)sizeof(temp))
  return error("cannot prepare package manifest");
 int fd=open(temp,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
 if(fd<0)return error("cannot create temporary manifest");
 FILE *f=fdopen(fd,"w");
 if(!f){close(fd);unlink(temp);return error("cannot write manifest");}
 int written=0;
 int status=walk(stageprefix,prefix,"",f,1,&written);
 if(fflush(f)!=0||fclose(f)!=0)status=-1;
 if(status!=0||written!=count||rename(temp,man)!=0){
  /* Partial installations require manual inspection; never record success. */
  unlink(temp);return error("staged commit incomplete; inspect prefix for partial files");
 }
 char deps[PTH],deps_tmp[PTH];
 if(snprintf(file,sizeof(file),"%s.deps",p->name)>=(int)sizeof(file)||
    metadata(deps,prefix,file)<0||
    snprintf(deps_tmp,sizeof(deps_tmp),"%s.tmp",deps)>=(int)sizeof(deps_tmp))
  return error("dependencies metadata path too long");
 fd=open(deps_tmp,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
 if(fd<0)return error("cannot record dependencies");
 f=fdopen(fd,"w");
 if(!f){close(fd);unlink(deps_tmp);return error("cannot write dependencies");}
 status=0;
 for(int i=0;i<p->runtime_count;i++)
  if(!safe_name(p->runtime_deps[i])||fprintf(f,"%s\n",p->runtime_deps[i])<0)status=-1;
 if(fflush(f)!=0||fclose(f)!=0)status=-1;
 if(status||rename(deps_tmp,deps)<0){unlink(deps_tmp);return error("cannot record dependencies");}
 fprintf(stderr,"[3PM] TRACKED      %s (%d files)\n",p->name,written);
 return 0;
}
int threepm_installed_list(const char *prefix){
 char dir[PTH];if(join(dir,sizeof(dir),prefix,"share/3pm/receipts")<0)return error("prefix too long");
 DIR *d=opendir(dir);
 if(!d){if(errno==ENOENT){puts("No tracked packages.");return 0;}return error("cannot read installed packages");}
 struct dirent *e;int found=0;
 while((e=readdir(d))){
  if(!safe_name(e->d_name))continue;
  char p[PTH],version[128];
  if(join(p,sizeof(p),dir,e->d_name)<0)continue;
  FILE *f=fopen(p,"r");if(!f)continue;
  if(fscanf(f,"%127s",version)==1){printf("%-24s %s\n",e->d_name,version);found++;}
  fclose(f);
 }
 closedir(d);if(!found)puts("No tracked packages.");return 0;
}
static int reverse_dep(const char *prefix,const char *name){
 char dir[PTH];if(join(dir,sizeof(dir),prefix,"share/3pm/owned")<0)return -1;
 DIR *d=opendir(dir);if(!d)return -1;
 struct dirent *e;int found=0;
 while((e=readdir(d))){
  const char *suffix=strstr(e->d_name,".deps");
  if(!suffix||strcmp(suffix,".deps"))continue;
  size_t n=(size_t)(suffix-e->d_name);
  if(n==strlen(name)&&!strncmp(e->d_name,name,n))continue;
  char fpath[PTH];if(join(fpath,sizeof(fpath),dir,e->d_name)<0){found=-1;break;}
  FILE *f=fopen(fpath,"r");if(!f){found=-1;break;}
  char line[256];
  while(fgets(line,sizeof(line),f)){
   line[strcspn(line,"\r\n")]=0;
   if(!strcmp(line,name)){
    fprintf(stderr,"[3PM] BLOCKED      %s depends on %s\n",e->d_name,name);
    found=1;break;
   }
  }
  fclose(f);
  if(found)break;
 }
 closedir(d);return found;
}
static int parse_entry(char *line,char *kind,char **value,char **relative){
 if(line[1]!='\t'||(line[0]!='F'&&line[0]!='L'))return -1;
 char *p=strchr(line+2,'\t');if(!p)return -1;
 *p=0;*kind=line[0];*value=line+2;*relative=p+1;
 (*relative)[strcspn(*relative,"\n")]=0;
 return clean_relative(*relative)?0:-1;
}
static int check_entries(const char *manifest,const char *prefix,int deleting){
 FILE *f=fopen(manifest,"r");if(!f)return -1;
 char *line=NULL;size_t cap=0;int seen=0,status=0;
 while(getline(&line,&cap,f)>=0){
  char kind,*expected,*rel,path[PTH],actual[PTH];
  if(parse_entry(line,&kind,&expected,&rel)<0||join(path,sizeof(path),prefix,rel)<0){status=-1;break;}
  struct stat st;
  if(lstat(path,&st)<0){status=-1;break;}
  if(kind=='F'){
   if(!S_ISREG(st.st_mode)||strlen(expected)!=64||target_hash(path,actual)<0||
      strcmp(actual,expected)){status=-1;break;}
  }else{
   if(!S_ISLNK(st.st_mode)||read_link(path,actual,sizeof(actual))<0||
      strcmp(actual,expected)){status=-1;break;}
  }
  if(deleting&&unlink(path)<0){status=-1;break;}
  seen++;
 }
 free(line);fclose(f);return status==0&&seen>0?0:-1;
}
int threepm_remove(const char *prefix,const char *name,int yes){
 if(!safe_name(name)||!prefix||prefix[0]!='/')return error("invalid removal arguments");
 char file[PTH],man[PTH],deps[PTH],receipt[PTH],receipt_dir[PTH];
 if(snprintf(file,sizeof(file),"%s.files",name)>=(int)sizeof(file)||
    metadata(man,prefix,file)<0||
    snprintf(file,sizeof(file),"%s.deps",name)>=(int)sizeof(file)||
    metadata(deps,prefix,file)<0||
    join(receipt_dir,sizeof(receipt_dir),prefix,"share/3pm/receipts")<0||
    join(receipt,sizeof(receipt),receipt_dir,name)<0)return error("removal path too long");
 struct stat st;
 if(lstat(man,&st)!=0)return error("no file manifest; legacy installations cannot be safely removed");
 int dep=reverse_dep(prefix,name);
 if(dep!=0)return error("reverse dependencies present or unreadable; removal blocked");
 if(check_entries(man,prefix,0)!=0)return error("installed files changed or missing; removal blocked");
 if(!yes){
  if(!isatty(STDIN_FILENO))return error("confirmation required; use --yes for unattended removal");
  fprintf(stderr,"[3PM] Remove %s from %s? [y/N] ",name,prefix);fflush(stderr);
  char answer[16];if(!fgets(answer,sizeof(answer),stdin)||(answer[0]!='y'&&answer[0]!='Y'))return error("cancelled");
 }
 if(check_entries(man,prefix,1)!=0)return error("removal incomplete; inspect installed files");
 if(unlink(man)<0||unlink(deps)<0||unlink(receipt)<0)
  return error("files removed but metadata cleanup failed");
 printf("[3PM] REMOVED      %s\n",name);return 0;
}
