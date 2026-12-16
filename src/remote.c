#include "remote.h"
#include "registry.h"
#include <ctype.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#define MAX_RESPONSE (2U * 1024U * 1024U)

typedef struct {
 const char *source, *base, *suffix, *container, *field;
} Adapter;
static const Adapter adapters[]={
 {"pypi","https://pypi.org/pypi/","/json","info","version"},
 {"crates-io","https://crates.io/api/v1/crates/","","crate","newest_version"},
 {"npm","https://registry.npmjs.org/","/latest",NULL,"version"},
 {"rubygems","https://rubygems.org/api/v1/gems/",".json",NULL,"version"},
 {"homebrew-core","https://formulae.brew.sh/api/formula/",".json","versions","stable"},
 {"homebrew-cask","https://formulae.brew.sh/api/cask/",".json",NULL,"version"},
 {"arch-aur","https://aur.archlinux.org/rpc/v5/info/","","results[]","Version"},
 {"arch-official","https://archlinux.org/packages/search/json/?name=","","results[]","pkgver"},
 {"debian","https://sources.debian.org/api/src/","/","versions[]","version"}
};
static int valid_package(const char *name) {
 size_t n=strlen(name);
 if(n==0 || n>110 || !isalnum((unsigned char)name[0])) return 0;
 for(const unsigned char *p=(const unsigned char *)name;*p;p++)
   if(!isalnum(*p) && *p!='_' && *p!='-' && *p!='.')return 0;
 return 1;
}
static int fetch_https(const char *url,char **out) {
 int fds[2];if(pipe(fds)<0){perror("3pm: pipe");return -1;}
 pid_t pid=fork();
 if(pid<0){perror("3pm: fork");close(fds[0]);close(fds[1]);return -1;}
 if(pid==0){
   close(fds[0]);
   if(dup2(fds[1],STDOUT_FILENO)<0)_exit(127);
   close(fds[1]);
   execlp("curl","curl","--fail","--silent","--show-error","--location",
          "--proto","=https","--proto-redir","=https","--max-redirs","3",
          "--connect-timeout","5","--max-time","15","--max-filesize","2097152",
          "--user-agent","3pm/0.2 (+https://github.com/Yicket-Industries/3pm)",
          "--",url,(char *)NULL);
   perror("3pm: curl (install curl first)");_exit(127);
 }
 close(fds[1]);
 char *buf=malloc(MAX_RESPONSE+1);
 if(!buf){close(fds[0]);int status;waitpid(pid,&status,0);return -1;}
 size_t count=0;int overflow=0;
 while(count<MAX_RESPONSE){
   ssize_t got=read(fds[0],buf+count,MAX_RESPONSE-count);
   if(got<0){if(errno==EINTR)continue;overflow=1;break;}
   if(got==0)break;
   count+=(size_t)got;
 }
 if(count==MAX_RESPONSE){char ch;ssize_t got=read(fds[0],&ch,1);if(got>0)overflow=1;}
 close(fds[0]);
 int status=0;if(waitpid(pid,&status,0)<0)status=-1;
 if(overflow || status==-1 || !WIFEXITED(status) || WEXITSTATUS(status)!=0){
    fprintf(stderr,"3pm: HTTPS metadata request failed%s\n",overflow?" (too large)":"");
    free(buf);return -1;
 }
 buf[count]=0;*out=buf;return 0;
}
/* Minimal non-executing JSON scanner: navigate object members without
   treating a key inside a nested value as an immediate object member. */
static const char *skip_string(const char *p){
 if(*p!='"')return NULL;
 p++;
 while(*p){
   if(*p=='"')return p+1;
   if(*p=='\\'){p++;if(!*p)return NULL;}
   p++;
 }return NULL;
}
static const char *white(const char *p){while(*p && isspace((unsigned char)*p))p++;return p;}
static const char *skip_value(const char *p,int depth){
 p=white(p);if(depth>48 || !*p)return NULL;
 if(*p=='"')return skip_string(p);
 if(*p=='{' || *p=='['){
   char closing=*p=='{'?'}':']';p=white(p+1);
   if(*p==closing)return p+1;
   for(;;) {
     if(closing=='}'){
       p=skip_string(white(p));if(!p)return NULL;
       p=white(p);if(*p++!=':')return NULL;
     }
     p=skip_value(p,depth+1);if(!p)return NULL;
     p=white(p);
     if(*p==closing)return p+1;
     if(*p++!=',')return NULL;
   }
 }
 if(!strncmp(p,"true",4))return p+4;
 if(!strncmp(p,"false",5))return p+5;
 if(!strncmp(p,"null",4))return p+4;
 if(*p=='-' || isdigit((unsigned char)*p)){
   p++;while(isdigit((unsigned char)*p)||*p=='.'||*p=='e'||*p=='E'||*p=='+'||*p=='-')p++;
   return p;
 }
 return NULL;
}
static const char *member(const char *obj,const char *key){
 const char *p=white(obj);if(*p++!='{')return NULL;
 for(;;){
   p=white(p);if(*p=='}')return NULL;
   const char *start=p+1;
   const char *end=skip_string(p);if(!end)return NULL;
   p=white(end);if(*p++!=':')return NULL;
   p=white(p);const char *after=skip_value(p,0);if(!after)return NULL;
   if((size_t)(end-start-1)==strlen(key)&&!strncmp(start,key,strlen(key)))return p;
   p=white(after);if(*p=='}')return NULL;
   if(*p++!=',')return NULL;
 }
}
static const char *first_array_object(const char *p){
 p=white(p);
 if(*p!='[')return NULL;
 p=white(p+1);
 if(*p!='{')return NULL;
 return p;
}
static const char *lookup_container(const char *root,const char *name){
 if(!name)return root;
 size_t n=strlen(name);
 if(n>2 && !strcmp(name+n-2,"[]")){
   char field[80];
   if(n-2>=sizeof(field))return NULL;
   memcpy(field,name,n-2);field[n-2]=0;
   const char *array=member(root,field);
   return array?first_array_object(array):NULL;
 }
 return member(root,name);
}
static int extract_string(const char *p,char *out,size_t limit){
 p=white(p);if(*p++!='"')return -1;
 size_t n=0;
 while(*p && *p!='"'){
   unsigned char c=(unsigned char)*p++;
   if(c=='\\'){c=(unsigned char)*p++;if(c!='/'&&c!='\\'&&c!='"')return -1;}
   if(c<32 || c>126 || n+1>=limit)return -1;
   out[n++]=(char)c;
 }
 if(*p!='"' || n==0)return -1;
 out[n]=0;return 0;
}
int threepm_remote_query(const char *registry_path,const char *source,const char *package){
 int supported=threepm_registry_supports_metadata(registry_path,source);
 if(supported<0)return 1;
 if(!supported){fprintf(stderr,"3pm: source is not registered as metadata-enabled: %s\n",source);return 2;}
 const Adapter *a=NULL;
 for(size_t i=0;i<sizeof(adapters)/sizeof(adapters[0]);i++)
   if(!strcmp(source,adapters[i].source)){a=&adapters[i];break;}
 if(!a){
   fprintf(stderr,"3pm: '%s' has no live metadata adapter yet\n",source);return 2;
 }
 if(!valid_package(package)){
   fprintf(stderr,"3pm: invalid package name (alphanumerics, dots, _ and - only)\n");return 2;
 }
 char url[1500];
 int len=snprintf(url,sizeof(url),"%s%s%s",a->base,package,a->suffix);
 if(len<0||(size_t)len>=sizeof(url))return 2;
 char *data=NULL;
 if(fetch_https(url,&data)<0)return 1;
 const char *obj=data;
 if(a->container)obj=lookup_container(obj,a->container);
 const char *field=obj?member(obj,a->field):NULL;
 char version[256];
 int ok=field && extract_string(field,version,sizeof(version))==0;
 if(!ok){fprintf(stderr,"3pm: unable to parse version field from %s\n",url);free(data);return 1;}
 printf("Source: %s\nPackage: %s\nLatest: %s\nMetadata: %s\nMode: metadata-only; no install\n",source,package,version,url);
 free(data);return 0;
}
