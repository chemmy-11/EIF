#include <stdio.h>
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
        unsigned logged_op, code, hz, gate_active;
        unsigned long long apply_tick;
        if (fscanf(pl_trace,"%u %u %llu %u %u",&logged_op,&code,&apply_tick,&hz,&gate_active) != 5 ||
            logged_op != op) return false;
        response[0] = code;
        response[1] = (uint32_t)apply_tick;
        response[2] = (uint32_t)(apply_tick >> 32);
        response[3] = hz;
        response[4] = gate_active;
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
    while (fgets(line,sizeof(line),stdin)) {
        size_t size = strlen(line);
        if (size && line[size-1] == '\n') {
            line[--size] = 0;
            handle((unsigned)size);
        }
    }
    if (pl_trace) fclose(pl_trace);
    return ferror(stdin) || ferror(stdout);
}
