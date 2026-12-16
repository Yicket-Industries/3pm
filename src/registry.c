#include "registry.h"
#include <ctype.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#define MAX_SOURCES 256
#define MAX_FIELD 1024

typedef struct {
  char id[96], platform[16], kind[64], url[MAX_FIELD], format[80], state[24], live[8];
} Source;
static Source sources[MAX_SOURCES];
static size_t source_count;

static int copy_field(char *dst, size_t limit, const char *src) {
  if (!*src || strlen(src)>=limit) return -1;
  strcpy(dst, src); return 0;
}
static int valid_token(const char *value) {
  if (!isalnum((unsigned char)*value)) return 0;
  for (const unsigned char *p=(const unsigned char *)value; *p; p++)
    if (!isalnum(*p) && *p!='-' && *p!='_') return 0;
  return 1;
}
static int valid_url(const char *url) {
  if (strncmp(url,"https://",8)!=0 || !url[8] || url[8]=='/' || strchr(url,'@')) return 0;
  for (const unsigned char *p=(const unsigned char *)url; *p; p++)
    if (*p<=32 || *p==127) return 0;
  return 1;
}
static int load_sources(const char *path) {
  FILE *fp=fopen(path,"r");
  if (!fp) {
    fprintf(stderr,"3pm: cannot open source registry '%s': %s\n",path,strerror(errno));return -1;
  }
  source_count=0;
  char *line=NULL;size_t capacity=0;ssize_t n;unsigned long line_no=0;int result=0;
  while ((n=getline(&line,&capacity,fp))>=0) {
    line_no++;
    if (n>8192) {fprintf(stderr,"3pm: registry line %lu too long\n",line_no);result=-1;break;}
    while (n && (line[n-1]=='\n'||line[n-1]=='\r'))line[--n]=0;
    if (!*line || *line=='#')continue;
    char *fields[8]={0};int count=0;
    char *cursor=line;
    fields[count++]=cursor;
    while (*cursor && count<8) {
      if (*cursor=='\t') { *cursor=0;fields[count++]=cursor+1; }
      cursor++;
    }
    if (count!=7 || source_count>=MAX_SOURCES) {
      fprintf(stderr,"3pm: registry line %lu must have exactly 7 fields\n",line_no);
      result=-1;break;
    }
    Source *s=&sources[source_count];memset(s,0,sizeof(*s));
    if (copy_field(s->id,sizeof(s->id),fields[0])<0 ||
        copy_field(s->platform,sizeof(s->platform),fields[1])<0 ||
        copy_field(s->kind,sizeof(s->kind),fields[2])<0 ||
        copy_field(s->url,sizeof(s->url),fields[3])<0 ||
        copy_field(s->format,sizeof(s->format),fields[4])<0 ||
        copy_field(s->state,sizeof(s->state),fields[5])<0 ||
        copy_field(s->live,sizeof(s->live),fields[6])<0 ||
        !valid_token(s->id) || !valid_token(s->kind) ||
        !valid_token(s->format) || !valid_url(s->url) ||
        (strcmp(s->platform,"linux") && strcmp(s->platform,"macos")) ||
        (strcmp(s->state,"catalog") && strcmp(s->state,"metadata")) ||
        (strcmp(s->live,"live") && strcmp(s->live,"no")) ||
        ((strcmp(s->state,"metadata")==0) != (strcmp(s->live,"live")==0))) {
      fprintf(stderr,"3pm: invalid source registry entry on line %lu\n",line_no);
      result=-1;break;
    }
    for (size_t i=0;i<source_count;i++)
      if (!strcmp(sources[i].id,s->id)) {
        fprintf(stderr,"3pm: duplicate source '%s' on line %lu\n",s->id,line_no);
        result=-1;break;
      }
    if (result<0)break;
    source_count++;
  }
  if (ferror(fp)) {fputs("3pm: error reading source registry\n",stderr);result=-1;}
  free(line);fclose(fp);return result;
}
static const char *default_path(const char *path) {
  if (path && *path)return path;
  const char *env=getenv("THREEPM_SOURCES");
  if (env && *env)return env;
  FILE *fp=fopen("./registry/sources.tsv","r");
  if (fp) {fclose(fp);return "./registry/sources.tsv";}
#ifdef THREEPM_DEFAULT_SOURCES
  return THREEPM_DEFAULT_SOURCES;
#else
  return "/usr/share/3pm/sources.tsv";
#endif
}
int threepm_registry_supports_metadata(const char *path, const char *source) {
  if (load_sources(default_path(path))<0) return -1;
  for (size_t i=0;i<source_count;i++) {
    if (!strcmp(sources[i].id,source))
      return !strcmp(sources[i].live,"live") ? 1 : 0;
  }
  return 0;
}
/* Transport probes check an endpoint's HTTPS availability, not whether a
   package adapter can parse a particular package. Prefer HEAD for project
   URLs, and GET for APIs that demonstrably reject homepage HEAD probes. */
typedef struct { const char *url; int get; } Probe;
static Probe probe_endpoint(const Source *s) {
 if(!strcmp(s->id,"crates-io"))
   return (Probe){"https://crates.io/api/v1/crates/serde",1};
 if(!strcmp(s->id,"npm"))
   return (Probe){"https://registry.npmjs.org/express/latest",1};
 return (Probe){s->url,0};
}
typedef struct {int status, curl_code;double seconds;} Attempt;
typedef struct {const char *label,*reason;int status,attempts;double seconds;int ok;} ProbeResult;
static Attempt attempt_probe(const Probe *p,int get) {
  Attempt a={0,127,0};int fds[2];
  if(pipe(fds)<0)return a;
  pid_t pid=fork();
  if(pid<0){close(fds[0]);close(fds[1]);return a;}
  if(pid==0){
    close(fds[0]);
    if(dup2(fds[1],STDOUT_FILENO)<0)_exit(127);
    close(fds[1]);
    FILE *nullfp=fopen("/dev/null","w");
    if(nullfp){dup2(fileno(nullfp),STDERR_FILENO);fclose(nullfp);}
    const char *method=get?"--get":"--head";
    /* --get enables GET, but omit it: curl defaults to GET. */
    if(get)
      execlp("curl","curl","--silent","--show-error","--location",
        "--fail","--proto","=https","--proto-redir","=https",
        "--max-redirs","3","--connect-timeout","5","--max-time","12",
        "--max-filesize","2097152",
        "--user-agent","3pm/0.2 (+https://github.com/Yicket-Industries/3pm)",
        "--output","/dev/null","--write-out","%{http_code} %{time_total}",
        "--",p->url,(char *)NULL);
    else
      execlp("curl","curl","--silent","--show-error","--location","--head",
        "--fail","--proto","=https","--proto-redir","=https",
        "--max-redirs","3","--connect-timeout","5","--max-time","12",
        "--user-agent","3pm/0.2 (+https://github.com/Yicket-Industries/3pm)",
        "--output","/dev/null","--write-out","%{http_code} %{time_total}",
        "--",p->url,(char *)NULL);
    (void)method;_exit(127);
  }
  close(fds[1]);char buf[96]={0};size_t nbuf=0;
  while(nbuf<sizeof(buf)-1) {
    ssize_t n=read(fds[0],buf+nbuf,sizeof(buf)-1-nbuf);
    if(n<0 && errno==EINTR)continue;
    if(n<=0)break;
    nbuf+=(size_t)n;
  }
  close(fds[0]);int status=0;pid_t waited;
  do {waited=waitpid(pid,&status,0);}while(waited<0 && errno==EINTR);
  a.curl_code=waited<0?127:WIFEXITED(status)?WEXITSTATUS(status):128;
  if(sscanf(buf,"%d %lf",&a.status,&a.seconds)!=2)a.status=0;
  return a;
}
static int probe_ok(Attempt a){return a.curl_code==0&&a.status>=200&&a.status<400;}
static const char *probe_reason(Attempt a){
  if(a.status==429)return "HTTP 429 rate limit";
  if(a.status>=500)return "HTTP 5xx server error";
  if(a.status>=400)return "HTTP 4xx rejection";
  switch(a.curl_code){
    case 5:case 6:return "DNS failure";
    case 7:return "connection failure";
    case 28:return "timeout";
    case 35:case 51:case 60:return "TLS failure";
    case 47:return "redirect failure";
    case 127:return "curl unavailable";
    default:return "transport failure";
  }
}
static ProbeResult probe_source(const Probe *p){
  ProbeResult r={0};Attempt a={0,0,0};int use_get=p->get;
  for(int i=0;i<3;i++){
    a=attempt_probe(p,use_get);r.attempts++;r.seconds+=a.seconds;
    if(probe_ok(a)){
      r.ok=1;r.label=r.attempts==1?"reachable":"unstable";
      r.reason=r.attempts==1?"first attempt":"recovered";break;
    }
    if(!use_get&&(a.status==403||a.status==405||a.status==501)){
      use_get=1;a=attempt_probe(p,1);r.attempts++;r.seconds+=a.seconds;
      if(probe_ok(a)){
        r.ok=1;r.label="unstable";r.reason="HEAD rejected; GET succeeded";break;
      }
    }
    if(a.status>=400&&a.status<500&&a.status!=429)break;
    if(i<2){
      struct timespec delay={0,250000000L};
      while(nanosleep(&delay,&delay)<0&&errno==EINTR){}
    }
  }
  r.status=a.status;
  if(!r.ok){
    r.label=a.status==429?"rate-limited":a.status>=400?"http-error":"unreachable";
    r.reason=probe_reason(a);
  }
  return r;
}
int threepm_registry_command(const char *path,const char *command,int argc,char **argv) {
  const char *where=default_path(path);
  if (load_sources(where)<0) return 1;
  if (!strcmp(command,"probe")) {
    if(argc!=1){fputs("Usage: 3pm probe SOURCE_ID|all\n",stderr);return 2;}
    size_t checked=0,reachable=0,unstable=0,limited=0;
    for(size_t i=0;i<source_count;i++) {
      Source *s=&sources[i];
      if(strcmp(argv[0],"all") && strcmp(argv[0],s->id))continue;
      Probe probe=probe_endpoint(s);
      ProbeResult result=probe_source(&probe);
      printf("%-20s %-13s %s  [%s; attempts=%d; HTTP=%03d; %.2fs]\n",
        s->id,result.label,probe.url,result.reason,result.attempts,
        result.status,result.seconds);
      checked++;if(result.ok){reachable++;if(!strcmp(result.label,"unstable"))unstable++;}
      if(!strcmp(result.label,"rate-limited"))limited++;
    }
    if(!checked){fprintf(stderr,"3pm: unknown source: %s\n",argv[0]);return 2;}
    printf("Transport probe: %zu/%zu reachable (%zu stable, %zu unstable, %zu rate-limited, %zu other failed; not package-adapter status)\n",
      reachable,checked,reachable-unstable,unstable,limited,checked-reachable-limited);
    return checked==reachable?0:1;
  }

  if (!strcmp(command,"repo")) {
    if (argc!=1) {fputs("Usage: 3pm repo SOURCE_ID\n",stderr);return 2;}
    for (size_t i=0;i<source_count;i++)if(!strcmp(sources[i].id,argv[0])) {
      const Source *s=&sources[i];
      printf("ID: %s\nPlatform: %s\nKind: %s\nURL: %s\nMetadata format: %s\nIntegration: %s\nLive?: %s\n",
             s->id,s->platform,s->kind,s->url,s->format,s->state,s->live);
      return 0;
    }
    fprintf(stderr,"3pm: unknown source: %s\n",argv[0]);return 1;
  }
  if (argc>1 || (argc==1 && strcmp(argv[0],"linux") && strcmp(argv[0],"macos") && strcmp(argv[0],"--validate"))) {
    fputs("Usage: 3pm repos [linux|macos|--validate]\n",stderr);return 2;
  }
  size_t linux_count=0,mac_count=0,metadata_count=0;
  for (size_t i=0;i<source_count;i++) {
    if (!strcmp(sources[i].platform,"linux"))linux_count++;else mac_count++;
    if (!strcmp(sources[i].live,"live"))metadata_count++;
  }
  if (argc==1 && !strcmp(argv[0],"--validate")) {
    printf("Source catalog valid: %zu total (%zu linux, %zu macos); live metadata adapters: %zu\n",
      source_count,linux_count,mac_count,metadata_count);
    return 0;
  }
  const char *filter=argc?argv[0]:NULL;size_t shown=0;
  for (size_t i=0;i<source_count;i++) {
    Source *s=&sources[i];
    if (filter && strcmp(filter,s->platform))continue;
    printf("%-20s %-5s %-17s %s\n",s->id,s->platform,s->format,s->url);
    shown++;
  }
  printf("Catalog: %zu shown, %zu total (%zu linux, %zu macos). Live metadata adapters: %zu.\n",
    shown,source_count,linux_count,mac_count,metadata_count);
  return 0;
}
