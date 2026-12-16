/* Synthetic public LibMMBD ABI fixture. XOR is test data, never AACS/BD+.
   No MakeMKV installation, disc, activation or decryption keys are used. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <dlfcn.h>

typedef void (*output_proc)(void *, uint32_t, const char *, const void *);
typedef struct { char root[4096]; char mode[64]; output_proc output; void *user; } Context;
void *mmbd_create_context(void *user, output_proc output, const char **args) {
    (void)args;
    Context *c = calloc(1, sizeof(Context)); Dl_info info;
    dladdr((void *)mmbd_create_context, &info);
    snprintf(c->root, sizeof(c->root), "%s", info.dli_fname);
    char *slash = strrchr(c->root, '/'); if (slash) *slash = 0;
    char path[4200]; snprintf(path,sizeof(path),"%s/mode",c->root);
    FILE *f = fopen(path,"r"); if (f) { fgets(c->mode,sizeof(c->mode),f); fclose(f); }
    c->output=output; c->user=user;
    snprintf(path,sizeof(path),"%s/started",c->root); f=fopen(path,"w"); if(f){fputs("yes",f);fclose(f);}
    return c;
}
int mmbd_open(void *value, const char *locator) {
    Context *c=value; char path[4200]; snprintf(path,sizeof(path),"%s/locator",c->root);
    FILE *f=fopen(path,"w"); if(f){fputs(locator,f);fclose(f);}
    if(strstr(c->mode,"blocked")) {
        pid_t child=fork();
        if(child==0){signal(SIGTERM,SIG_IGN);for(;;)pause();}
        snprintf(path,sizeof(path),"%s/child",c->root); f=fopen(path,"w"); if(f){fprintf(f,"%d",child);fclose(f);}
        for(;;)pause();
    }
    if(strstr(c->mode,"open-error")){if(c->output)c->output(c->user,0x20000000,"Synthetic source not supported",NULL);return -5;}
    return 0;
}
int mmbd_decrypt_unit(void *value, uint32_t id, uint64_t offset, uint8_t *bytes) {
    Context *c=value; char path[4200]; snprintf(path,sizeof(path),"%s/calls",c->root);
    FILE *f=fopen(path,"a");if(f){fprintf(f,"%u %llu\n",id,(unsigned long long)offset);fclose(f);}
    if(strstr(c->mode,"decrypt-error"))return -4;
    if(strstr(c->mode,"garbage")){memset(bytes,0,6144);return 0;}
    if(bytes[0]&0xc0){for(int i=16;i<6144;i++)bytes[i]^=0xa5;bytes[0]&=0x3f;}
    return 2; /* Positive BD+ fixup count is success in the public implementation. */
}
void mmbd_destroy_context(void *value) {
    Context *c=value;char path[4200];snprintf(path,sizeof(path),"%s/destroyed",c->root);
    FILE *f=fopen(path,"w");if(f){fputs("yes",f);fclose(f);}free(c);
}
