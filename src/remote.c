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
 {"debian","https://sources.debian.org/api/src/","/","versions[]","version"},
 {"macports","https://ports.macports.org/api/v1/ports/","/",NULL,"version"},
 {"cpan","https://fastapi.metacpan.org/v1/release/","",NULL,"version"},
 {"maven-central","https://search.maven.org/solrsearch/select?q=","","response.docs[]","latestVersion"},
 {"conda-forge","https://api.anaconda.org/package/conda-forge/","",NULL,"latest_version"},
 {"ubuntu","https://api.launchpad.net/1.0/ubuntu/+archive/primary?ws.op=getPublishedSources&source_name=","&exact_match=true","entries[]","source_package_version"},
 {"void-packages","https://raw.githubusercontent.com/void-linux/void-packages/master/srcpkgs/","/template",NULL,NULL},
 {"spack","https://raw.githubusercontent.com/spack/spack-packages/develop/repos/spack_repo/builtin/packages/","/package.py",NULL,NULL},
 {"gnome","https://gitlab.gnome.org/api/v4/projects/GNOME%2F","/repository/tags?per_page=1&order_by=updated&sort=desc",NULL,"name"},
 {"xfce","https://gitlab.xfce.org/api/v4/projects/xfce%2F","/repository/tags?per_page=1&order_by=updated&sort=desc",NULL,"name"},
 {"kde","https://invent.kde.org/api/v4/projects/plasma%2F","/repository/tags?per_page=1&order_by=updated&sort=desc",NULL,"name"},
 {"kernel-org","https://www.kernel.org/releases.json","",NULL,"version"},
 {"cachyos","https://repology.org/api/v1/project/","",NULL,"version"},
 {"endeavouros","https://repology.org/api/v1/project/","",NULL,"version"},
 {"pardus","https://repology.org/api/v1/project/","",NULL,"version"},
 {"rpmfusion","https://repology.org/api/v1/project/","",NULL,"version"},
 {"fink","https://repology.org/api/v1/project/","",NULL,"version"},
 {"rudix","https://repology.org/api/v1/project/","",NULL,"version"},
 {"luarocks","https://repology.org/api/v1/project/","",NULL,"version"},
 {"gnu-ftp","https://ftp.gnu.org/gnu/","/",NULL,NULL},
 {"pkgx-pantry","https://dist.pkgx.dev/","/versions.txt",NULL,NULL},
 {"flakehub","https://api.flakehub.com/f/","/releases",NULL,"version"},
 {"crux-ports","https://repology.org/api/v1/project/","",NULL,"version"},
 {"gnu-guix","https://repology.org/api/v1/project/","",NULL,"version"},
 {"chimera-cports","https://repology.org/api/v1/project/","",NULL,"version"},
 {"kiss","https://repology.org/api/v1/project/","",NULL,"version"},
 {"exherbo","https://repology.org/api/v1/project/","",NULL,"version"},
 {"solus","https://repology.org/api/v1/project/","",NULL,"version"},
 {"mageia","https://repology.org/api/v1/project/","",NULL,"version"},
 {"openmandriva","https://repology.org/api/v1/project/","",NULL,"version"},
 {"openwrt","https://repology.org/api/v1/project/","",NULL,"version"},
 {"pkgsrc","https://repology.org/api/v1/project/","",NULL,"version"},
 {"nixpkgs","https://pkg.bot/api/repos/nix_unstable/","",NULL,"version"},
 {"gentoo","https://pkg.bot/api/repos/gentoo/","",NULL,"version"},
 {"alpine-aports","https://pkg.bot/api/repos/alpine_edge/","",NULL,"version"},
 {"fedora","https://pkg.bot/api/repos/fedora_44/","",NULL,"version"},
 {"opensuse","https://pkg.bot/api/repos/opensuse_tumbleweed/","",NULL,"version"},
 {"slackbuilds","https://pkg.bot/api/repos/slackbuilds/","",NULL,"version"},
 {"artix","https://pkg.bot/api/repos/artix/","",NULL,"version"},
 {"manjaro","https://pkg.bot/api/repos/manjaro_stable/","",NULL,"version"},
 {"kali","https://pkg.bot/api/repos/kali_rolling/","",NULL,"version"},
 {"parrot","https://pkg.bot/api/repos/parrot/","",NULL,"version"}
};
static int valid_package(const char *name) {
 size_t n=strlen(name);
 if(n==0 || n>110 || !isalnum((unsigned char)name[0])) return 0;
 for(const unsigned char *p=(const unsigned char *)name;*p;p++)
   if(!isalnum(*p) && *p!='_' && *p!='-' && *p!='.' && *p!='~')return 0;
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
 const char *dot=strchr(name,'.');
 if(dot){
   char first[80];
   size_t n=(size_t)(dot-name);
   if(!n || n>=sizeof(first))return NULL;
   memcpy(first,name,n);first[n]=0;
   const char *next=member(root,first);
   return next?lookup_container(next,dot+1):NULL;
 }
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
/* Read only a literal, unquoted shell assignment. Never evaluate templates. */
static int extract_shell_version(const char *data,const char *key,char *out,size_t cap){
 size_t keylen=strlen(key);
 for(const char *p=data;*p;){
   const char *end=strchr(p,'\n');if(!end)end=p+strlen(p);
   if((size_t)(end-p)>keylen && !strncmp(p,key,keylen) && p[keylen]=='='){
     const char *v=p+keylen+1;
     size_t n=(size_t)(end-v);
     if(n && v[n-1]=='\r')n--;
     if(!n || n>=cap)return -1;
     for(size_t i=0;i<n;i++){
       unsigned char ch=(unsigned char)v[i];
       if(!(isalnum(ch)||ch=='.'||ch=='_'||ch=='+'||ch=='-'||ch==':'))return -1;
     }
     memcpy(out,v,n);out[n]=0;return 0;
   }
   p=*end?end+1:end;
 }
 return -1;
}
/* Parse a declared numeric release from Spack recipes, without importing Python.
   Spack usually lists preferred releases first, but this is not an ordering guarantee. */
static int extract_spack_version(const char *data,char *out,size_t cap){
 for(const char *p=data;*p;){
   const char *e=strchr(p,'\n');if(!e)e=p+strlen(p);
   const char *s=p;
   while(s<e && (*s==' '||*s=='\t'))s++;
   if(e-s>=10 && !strncmp(s,"version(",8)){
     s+=8;while(s<e && (*s==' '||*s=='\t'))s++;
     if(s<e && (*s=='"' || *s=='\'')){
       char q=*s++;
       const char *start=s;
       while(s<e && *s!=q)s++;
       size_t n=(size_t)(s-start);
       if(s<e && n && n<cap && isdigit((unsigned char)*start)){
         int valid=1;
         for(size_t j=0;j<n;j++){
           unsigned char ch=(unsigned char)start[j];
           if(!(isalnum(ch)||ch=='.'||ch=='_'||ch=='+'||ch=='-')){valid=0;break;}
         }
         if(valid){memcpy(out,start,n);out[n]=0;return 0;}
       }
     }
   }
   p=*e?e+1:e;
 }
 return -1;
}
/* Repology is an indexed project catalog, not a direct upstream release feed.
   Require a source-family match at a word boundary before reading versions. */
static const char *repology_family(const char *source){
 if(!strcmp(source,"crux-ports"))return "crux";
 if(!strcmp(source,"gnu-guix"))return "guix";
 if(!strcmp(source,"chimera-cports"))return "chimera";
 if(!strcmp(source,"kiss"))return "kiss";
 if(!strcmp(source,"exherbo"))return "exherbo";
 if(!strcmp(source,"solus"))return "solus";
 if(!strcmp(source,"mageia"))return "mageia";
 if(!strcmp(source,"openmandriva"))return "openmandriva";
 if(!strcmp(source,"openwrt"))return "openwrt";
 if(!strcmp(source,"pkgsrc"))return "pkgsrc";
 if(!strcmp(source,"cachyos"))return "cachyos";
 if(!strcmp(source,"endeavouros"))return "endeavouros";
 if(!strcmp(source,"pardus"))return "pardus";
 if(!strcmp(source,"rpmfusion"))return "rpmfusion";
 if(!strcmp(source,"fink"))return "fink";
 if(!strcmp(source,"rudix"))return "rudix";
 if(!strcmp(source,"luarocks"))return "luarocks";
 return NULL;
}
static int matches_family(const char *actual,const char *prefix){
 size_t n=strlen(prefix);
 return !strncmp(actual,prefix,n) &&
   (actual[n]==0 || actual[n]=='_' || actual[n]=='-');
}
static int repology_lookup(const char *data,const char *family,
                          char *repo,size_t repo_cap,
                          char *version,size_t version_cap){
 const char *p=white(data);
 if(*p!='[')return -1;
 p=white(p+1);
 while(*p && *p!=']'){
   if(*p!='{')return -1;
   const char *rp=member(p,"repo"),*vp=member(p,"version");
   char candidate[128],ver[256];
   if(rp && vp &&
      extract_string(rp,candidate,sizeof(candidate))==0 &&
      extract_string(vp,ver,sizeof(ver))==0 &&
      matches_family(candidate,family)){
     if(strlen(candidate)>=repo_cap || strlen(ver)>=version_cap)return -1;
     strcpy(repo,candidate);strcpy(version,ver);return 0;
   }
   const char *end=skip_value(p,0);
   if(!end)return -1;
   p=white(end);
   if(*p==',')p=white(p+1);
   else if(*p!=']')return -1;
 }
 return -1;
}
/* Sorted pkgx version listings: report the final non-empty entry. */
static int last_listed_version(const char *data,char *out,size_t cap){
 int found=0;
 for(const char *p=data;*p;){
   const char *e=strchr(p,'\n');if(!e)e=p+strlen(p);
   const char *s=p;while(s<e && (*s==' '||*s=='\t'))s++;
   const char *end=e;while(end>s && (end[-1]=='\r'||end[-1]==' '))end--;
   size_t n=(size_t)(end-s);
   if(n>0){
     if(n>=cap || !isdigit((unsigned char)s[0]))return -1;
     for(size_t k=0;k<n;k++)
       if(!(isalnum((unsigned char)s[k])||s[k]=='.'||s[k]=='-'||s[k]=='+'||s[k]=='_'))return -1;
     memcpy(out,s,n);out[n]=0;found=1;
   }
   p=*e?e+1:e;
 }
 return found?0:-1;
}
/* FTP directory listing: extract a package-prefixed .tar.gz archive name.
   This is an archive present on the server, NOT necessarily newest. */
static int ftp_archive_version(const char *data,const char *package,char *out,size_t cap){
 char prefix[128];
 int n=snprintf(prefix,sizeof(prefix),"href=\"%s-",package);
 if(n<=0||(size_t)n>=sizeof(prefix))return -1;
 const char *p=strstr(data,prefix);
 while(p){
   const char *start=p+n;
   const char *end=strstr(start,".tar.gz\"");
   if(end){
     size_t len=(size_t)(end-start);
     if(len>0 && len<cap && isdigit((unsigned char)start[0])){
       int ok=1;
       for(size_t i=0;i<len;i++){
         unsigned char ch=(unsigned char)start[i];
         if(!(isalnum(ch)||ch=='.'||ch=='-'||ch=='+'||ch=='_')){ok=0;break;}
       }
       if(ok){memcpy(out,start,len);out[len]=0;return 0;}
     }
   }
   p=strstr(p+1,prefix);
 }
 return -1;
}
/* pkg.bot /packages?name= returns data[] with partial name matches.
   Only accept an exact repository ID AND package slug, never the first hit. */
static const char *pkg_bot_exact(const char *data,const char *repo,
                                 const char *package){
 const char *arr=member(data,"data");
 const char *p=arr?white(arr):NULL;
 if(!p || *p!='[')return NULL;
 p=white(p+1);
 while(*p && *p!=']'){
   if(*p!='{')return NULL;
   const char *rp=member(p,"repo"),*sp=member(p,"slug"),*vp=member(p,"version");
   char candidate_repo[128],candidate_slug[256],candidate_version[256];
   if(rp && sp && vp &&
      extract_string(rp,candidate_repo,sizeof(candidate_repo))==0 &&
      extract_string(sp,candidate_slug,sizeof(candidate_slug))==0 &&
      extract_string(vp,candidate_version,sizeof(candidate_version))==0 &&
      !strcmp(repo,candidate_repo) && !strcmp(package,candidate_slug)){
     return vp;
   }
   const char *next=skip_value(p,0);
   if(!next)return NULL;
   p=white(next);
   if(*p==',')p=white(p+1);
   else if(*p!=']')return NULL;
 }
 return NULL;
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
 const char *rep_family=repology_family(source);
 const int pkg_bot=strncmp(a->base,"https://pkg.bot/api/repos/",26)==0;
 char url[1500];
 int len=-1;
 if(!strcmp(source,"kernel-org")){
   if(strcmp(package,"stable") && strcmp(package,"mainline") && strcmp(package,"linux-next") && strncmp(package,"longterm",8)){
     fputs("3pm: kernel-org accepts stable, mainline, linux-next, or longterm\n",stderr);return 2;
   }
   len=snprintf(url,sizeof(url),"%s",a->base);
 }else if(!strcmp(source,"maven-central")){
   const char *sep=strchr(package,':');
   if(!sep || sep==package || !sep[1] || strchr(sep+1,':')){
     fputs("3pm: Maven package must be group:artifact\n",stderr);return 2;
   }
   char group[112];
   size_t n=(size_t)(sep-package);
   if(n>=sizeof(group))return 2;
   memcpy(group,package,n);group[n]=0;
   if(!valid_package(group) || !valid_package(sep+1)){
     fputs("3pm: invalid Maven group or artifact\n",stderr);return 2;
   }
   len=snprintf(url,sizeof(url),
     "%sg%%3A%%22%s%%22%%20AND%%20a%%3A%%22%s%%22&rows=1&wt=json",
     a->base,group,sep+1);
 }else if(!strcmp(source,"flakehub") || !strcmp(source,"pkgx-pantry")){
   /* Use ~ to separate path components; never allow raw '/' or traversal. */
   if(!valid_package(package)){fputs("3pm: invalid package name\n",stderr);return 2;}
   const char *sep=strchr(package,'~');
   if(!sep || sep==package || !sep[1] || strchr(sep+1,'~')){
     fputs("3pm: expected ORG~PROJECT or DOMAIN~PROJECT\n",stderr);return 2;
   }
   char first[112],second[112];
   size_t first_len=(size_t)(sep-package);
   if(first_len>=sizeof(first))return 2;
   memcpy(first,package,first_len);first[first_len]=0;
   snprintf(second,sizeof(second),"%s",sep+1);
   if(!valid_package(first)||!valid_package(second))return 2;
   len=snprintf(url,sizeof(url),"%s%s/%s%s",a->base,first,second,a->suffix);
 }else{
   if(!valid_package(package)){
     fputs("3pm: invalid package name (alphanumerics, dots, _ and - only)\n",stderr);
     return 2;
   }
   if(pkg_bot)len=snprintf(url,sizeof(url),"%spackages?name=%s",a->base,package);
   else len=snprintf(url,sizeof(url),"%s%s%s",a->base,package,a->suffix);
 }
 if(len<0||(size_t)len>=sizeof(url))return 2;
 char *data=NULL;
 if(fetch_https(url,&data)<0)return 1;
 const char *obj=data;
 if(a->container)obj=lookup_container(obj,a->container);
 const int gitlab_tags=(!strcmp(source,"gnome") || !strcmp(source,"xfce") || !strcmp(source,"kde"));
 if(gitlab_tags)obj=first_array_object(data);
 if(!strcmp(source,"flakehub"))obj=first_array_object(data);
 if(pkg_bot){
   const char *start=a->base+26;
   size_t n=strlen(start);
   char expected_repo[128];
   if(n<2 || n>=sizeof(expected_repo) || start[n-1]!='/'){
     free(data);return 1;
   }
   memcpy(expected_repo,start,n-1);expected_repo[n-1]=0;
   const char *exact=pkg_bot_exact(data,expected_repo,package);
   if(!exact){
     fprintf(stderr,"3pm: exact package '%s' not found in %s index\n",package,expected_repo);
     free(data);return 1;
   }
   obj=NULL; /* pkg.bot has no single-object version at the response root. */
   /* Parse the matched version without traversing unrelated search results. */
   char matched_version[256];
   if(extract_string(exact,matched_version,sizeof(matched_version))<0){
     free(data);return 1;
   }
   printf("Source: %s\nPackage: %s\nIndexed version: %s\nMetadata: %s\nMode: metadata-only; no install\n",
          source,package,matched_version,url);
   free(data);return 0;
 }
 if(!strcmp(source,"kernel-org")){
   const char *arr=member(data,"releases");
   const char *p=arr?white(arr):NULL;
   if(!p || *p!='['){fputs("3pm: bad kernel releases payload\n",stderr);free(data);return 1;}
   p=white(p+1);obj=NULL;
   while(*p && *p!='}'){
     if(*p!='{')break;
     const char *mon=member(p,"moniker");
     char name[64];
     int match=mon && extract_string(mon,name,sizeof(name))==0 && !strcmp(name,package);
     if(match){obj=p;break;}
     const char *end=skip_value(p,0);
     if(!end)break;
     p=white(end);
     if(*p==',')p=white(p+1);
     else break;
   }
   if(!obj){fprintf(stderr,"3pm: kernel release channel not found: %s\n",package);free(data);return 1;}
 }
 const char *field=(obj && a->field)?member(obj,a->field):NULL;
 char repology_repo[128]={0};
 char version[256];
 int ok;
 if(!strcmp(source,"void-packages"))ok=extract_shell_version(data,"version",version,sizeof(version))==0;
 else if(!strcmp(source,"spack"))ok=extract_spack_version(data,version,sizeof(version))==0;
 else if(rep_family)ok=repology_lookup(data,rep_family,repology_repo,sizeof(repology_repo),version,sizeof(version))==0;
 else if(!strcmp(source,"pkgx-pantry"))ok=last_listed_version(data,version,sizeof(version))==0;
 else if(!strcmp(source,"gnu-ftp"))ok=ftp_archive_version(data,package,version,sizeof(version))==0;
 else ok=field && extract_string(field,version,sizeof(version))==0;
 if(!ok){fprintf(stderr,"3pm: unable to parse version field from %s\n",url);free(data);return 1;}
 printf("Source: %s\nPackage: %s\n%s: %s\nMetadata: %s\nMode: metadata-only; no install\n",source,package,(!strcmp(source,"gnu-ftp"))?"Listed archive":(!strcmp(source,"pkgx-pantry"))?"Listed version":(!strcmp(source,"flakehub"))?"Listed release":(pkg_bot||rep_family)?"Indexed version":gitlab_tags?"Recently updated tag":!strcmp(source,"spack")?"Declared version":"Latest",version,url);
 if(rep_family)printf("Indexed repository: %s\n",repology_repo);
 free(data);return 0;
}
