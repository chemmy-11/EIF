#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define PRJ17_REPLAY
#include "../fw/s0c1.c"

static FILE *pl_trace;

static void transmit(char byte)
{
    putchar(byte);
}

static bool invoke(const uint32_t words[4], uint32_t response[16])
{
    static uint32_t tick = 900;
    static bool active = false;
    unsigned op = words[0] & 255;
    memset(response,0,16*sizeof(*response));
    if (op == OPEN) active = true;
    else if (op == CLOSE || op == RESET_RUN) active = false;
    response[1] = ++tick;
    response[3] = 156250000;
    response[4] = active;
    response[6] = 128;
    response[8] = 3;
    if (pl_trace) {
        unsigned value;
        for(int i=3;i>=0;i--) {
            if (fscanf(pl_trace,"%8x",&value)!=1 || value!=words[i]) {
                fprintf(stderr,"UNMATCHED request word %d op %u",i,op);
                exit(5);
            }
        }
        for(int i=15;i>=0;i--) {
            if (fscanf(pl_trace,"%8x",&value)!=1) exit(6);
            response[i]=value;
        }
    }
    fprintf(stderr,"PL_STUB op=%u words=%08lx%08lx%08lx%08lx tick=%lu\n",op,
        (unsigned long)words[3],(unsigned long)words[2],(unsigned long)words[1],
        (unsigned long)words[0],(unsigned long)response[1]);
    return true;
}

static bool device_ready(void)
{
    return true;
}

int main(int argc, char **argv)
{
    if (argc > 1 && !(pl_trace = fopen(argv[1],"r"))) return 2;
    setvbuf(stdout,NULL,_IONBF,0);
    while (fgets(line,sizeof(line),stdin)) {
        size_t size = strlen(line);
        if (size && line[size-1] == '\n') {
            line[--size] = 0;
            handle((unsigned)size);
            putchar(0);
        }
    }
    if (pl_trace) {
        unsigned value;
        if(fscanf(pl_trace,"%x",&value)==1) return 7;
        fclose(pl_trace);
    }
    return ferror(stdin) || ferror(stdout);
}
