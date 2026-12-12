#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

#define MAX_WIRE 256
#define MAX_RUN 16
#define RUN_HISTORY 512
#define UART ((volatile uint32_t *)0x40600000u)
#define REGS ((volatile uint32_t *)0x44a00000u)
enum { ARM=1, OPEN, CLOSE, RESET_RUN, STATUS, READ_EVENTS };

static char line[MAX_WIRE + 1], original[MAX_WIRE + 1], last_line[MAX_WIRE + 1];
static char active_run[MAX_RUN + 1], last_run[MAX_RUN + 1];
static char retired[RUN_HISTORY][MAX_RUN + 1];
static char last_applied[80];
static const char *last_error;
static uint32_t last_cmd, retired_count;
static volatile uint32_t invalid_frames;

#ifndef PRJ17_REPLAY
void *memset(void *destination, int byte, size_t count)
{
    volatile unsigned char *p = destination;
    while (count--) *p++ = (unsigned char)byte;
    return destination;
}
#endif

static bool equal(const char *a, const char *b)
{
    while (*a && *a == *b) { ++a; ++b; }
    return *a == *b;
}

static void copy(char *to, const char *from)
{
    while ((*to++ = *from++)) {}
}

static char *append(char *to, const char *from)
{
    while (*from) *to++ = *from++;
    *to = 0;
    return to;
}

static char *number(char *to, uint64_t value)
{
    char reverse[20];
    unsigned end = 0;
    do {
        reverse[end++] = '0' + value % 10;
        value /= 10;
    } while (value);
    while (end) *to++ = reverse[--end];
    *to = 0;
    return to;
}

static uint32_t checksum(const char *begin, const char *end)
{
    uint32_t crc = 0xffffffffu;
    while (begin != end) {
        crc ^= (uint8_t)*begin++;
        for (unsigned bit = 0; bit < 8; ++bit)
            crc = (crc >> 1) ^ ((crc & 1) ? 0xedb88320u : 0);
    }
    return ~crc;
}

static bool decimal(const char *from, const char *end, uint32_t *result)
{
    if (from == end || (*from == '0' && from + 1 != end)) return false;
    uint32_t value = 0;
    while (from != end) {
        unsigned digit = (unsigned)(*from++ - '0');
        if (digit > 9 || value > (0xffffffffu-digit)/10) return false;
        value = 10*value + digit;
    }
    *result = value;
    return true;
}

static const char *delimiter(const char *from, char delimiter_byte)
{
    while (*from && *from != delimiter_byte) ++from;
    return from;
}

#ifdef PRJ17_REPLAY
static void transmit(char byte);
static bool invoke(const uint32_t words[4], uint32_t response[16]);
static bool device_ready(void);
#else
static void transmit(char byte)
{
    while (UART[2] & 8u) {}
    UART[1] = (uint8_t)byte;
}

static bool device_ready(void)
{
    return (REGS[4] & 4u) != 0;
}
#endif

static void reply(char *fields[], const char *verb, const char *args)
{
    static const char hex[] = "0123456789ABCDEF";
    char body[MAX_WIRE], *end = body;
    for (unsigned index = 0; index < 5; ++index) {
        end = append(end, fields[index]);
        *end++ = '|';
    }
    end = append(end, verb);
    *end++ = '|';
    end = append(end, args);
    uint32_t crc = checksum(body,end);
    for (char *p = body; p != end; ++p) transmit(*p);
    transmit('|');
    for (int shift = 28; shift >= 0; shift -= 4) transmit(hex[(crc >> shift) & 15u]);
    transmit('\n');
}

static bool run_valid(const char *run)
{
    unsigned size = 0;
    for (; *run; ++run, ++size)
        if (!((*run >= 'A' && *run <= 'Z') || (*run >= 'a' && *run <= 'z') ||
              (*run >= '0' && *run <= '9') || *run == '_' || *run == '-'))
            return false;
    return size > 0 && size <= MAX_RUN;
}

static bool split_line(char *fields[], unsigned size, uint32_t *command)
{
    if (size < 23) return false;
    char *separator = line + size - 9;
    if (*separator != '|') return false;
    uint32_t footer = 0;
    for (char *p = separator + 1; p != line + size; ++p) {
        unsigned digit;
        if (*p >= '0' && *p <= '9') digit = *p - '0';
        else if (*p >= 'A' && *p <= 'F') digit = *p - 'A' + 10;
        else return false;
        footer = (footer << 4) | digit;
    }
    if (footer != checksum(line,separator)) return false;
    *separator = 0;
    unsigned count = 1;
    fields[0] = line;
    for (char *p = line; p != separator; ++p) {
        if (*p == '|') {
            if (count == 7 || p == fields[count-1]) return false;
            *p = 0;
            fields[count++] = p + 1;
        }
    }
    return count == 7 && *fields[6] && equal(fields[0],"S0C1") &&
           run_valid(fields[3]) && decimal(fields[4],delimiter(fields[4],0),command) && *command;
}

static int command_args(const char *verb, const char *args, uint32_t words[4])
{
    if (equal(verb,"ARM")) {
        for (unsigned index = 1; index < 4; ++index) {
            const char *end = delimiter(args,',');
            if (*end != ',' || !decimal(args,end,&words[index]) || !words[index]) return 0;
            args = end + 1;
        }
        if (!equal(args,"E2E") && !equal(args,"SNF")) return 0;
        if (equal(args,"SNF")) words[0] |= 0x200;
        return ARM;
    }
    if (equal(verb,"OPEN")) {
        const char *end = delimiter(args,',');
        if (*end != ',' || !decimal(args,end,&words[1]) || !words[1] || words[1] > 20000) return 0;
        if (equal(end+1,"META")) words[0] |= 0x100;
        else if (!equal(end+1,"DATA")) return 0;
        return OPEN;
    }
    if (equal(verb,"CLOSE")) return equal(args,"-") ? CLOSE : 0;
    if (equal(verb,"RESET_RUN")) return equal(args,"-") ? RESET_RUN : 0;
    if (equal(verb,"STATUS")) {
        if (equal(args,"OUT")) { words[0] |= 0x400; return STATUS; }
        return equal(args,"-") || equal(args,"RELAY") ? STATUS : 0;
    }
    if (equal(verb,"READ_EVENTS"))
        return decimal(args,delimiter(args,0),&words[1]) ? READ_EVENTS : 0;
    return -1;
}

#ifndef PRJ17_REPLAY
static bool invoke(const uint32_t words[4], uint32_t response[16])
{
    for (unsigned tries=0; REGS[4] & 2u; ++tries)
        if (tries == 2000000) return false;
    for (unsigned index=0; index<4; ++index) REGS[index] = words[index];
    REGS[4] = 1;
    for (unsigned tries=0; !(REGS[4] & 1u); ++tries)
        if (tries == 2000000) return false;
    for (unsigned index=0; index<16; ++index) response[index] = REGS[16+index];
    return true;
}
#endif

static void result_status(char *fields[], const uint32_t response[16])
{
    uint32_t flags = response[8];
    const uint32_t status[] = {response[4],response[3],response[5],response[6],
                               response[6]*2048,response[7],flags&1,(flags>>1)&1,
                               (flags>>2) | (invalid_frames ? 8 : 0)};
    char payload[128], *end = payload;
    for (unsigned index=0; index<sizeof(status)/sizeof(status[0]); ++index) {
        if (index) *end++ = ',';
        end = number(end,status[index]);
    }
    reply(fields,"RESULT",payload);
}

static void result_event(char *fields[], uint32_t cursor, const uint32_t response[16])
{
    const char *event;
    switch (response[5]) {
    case ARM: event = "ARM"; break;
    case OPEN: event = "OPEN"; break;
    case CLOSE: event = "CLOSE"; break;
    case 7: event = "EXPIRE"; break;
    default: reply(fields,"RESULT","END"); return;
    }
    char payload[128], *end = number(payload,cursor+1);
    *end++ = ',';
    end = append(end,event);
    *end++ = ',';
    end = number(end,((uint64_t)response[7]<<32)|response[6]);
    *end++ = ',';
    end = number(end,response[3]);
    *end++ = ',';
    end = number(end,response[8]);
    append(end,",4294967295,RELAY,0,0");
    reply(fields,"RESULT",payload);
}

static void handle(unsigned size)
{
    char *fields[7];
    uint32_t cmd;
    copy(original,line);
    if (!split_line(fields,size,&cmd)) { ++invalid_frames; return; }
    const char *run = fields[3], *verb = fields[5], *args = fields[6];
    if (!equal(fields[1],"B") || !equal(fields[2],"G2")) {
        reply(fields,"NACK","WRONG_BOARD");
        return;
    }
    if (equal(verb,"PING")) {
        reply(fields,equal(args,"-") ? "RESULT" : "NACK",equal(args,"-") ? "S0C1" : "BAD_ARG");
        return;
    }
    uint32_t words[4] = {0}, response[16];
    int op = command_args(verb,args,words);
    if (op <= 0) { reply(fields,"NACK",op ? "BAD_OP" : "BAD_ARG"); return; }
    bool changes = op <= RESET_RUN;
    if (changes && equal(run,last_run) && cmd == last_cmd) {
        if (!equal(original,last_line)) reply(fields,"NACK","CMD_CONFLICT");
        else {
            reply(fields,"RECEIVED","-");
            if (last_error) reply(fields,"NACK",last_error);
            else reply(fields,"APPLIED",last_applied);
        }
        return;
    }
    if (changes && (op != ARM || *active_run)) {
        if (!equal(run,active_run)) {
            reply(fields,"NACK",op == ARM ? "BUSY" : "STALE");
            return;
        }
        if (cmd <= last_cmd) { reply(fields,"NACK","STALE"); return; }
    }
    if (op == ARM) {
        for (unsigned index=0; index<retired_count; ++index)
            if (equal(run,retired[index])) { reply(fields,"NACK","STALE"); return; }
        if (retired_count == RUN_HISTORY) { reply(fields,"NACK","NO_CAPACITY"); return; }
        if (*active_run) { reply(fields,"NACK","BUSY"); return; }
    }
    if (op == READ_EVENTS && !equal(run,active_run)) {
        reply(fields,"NACK","STALE"); return;
    }
    if (!device_ready()) { reply(fields,"NACK","NOT_READY"); return; }
    words[0] |= (uint32_t)op;
    if (changes) {
        last_cmd = cmd;
        copy(last_run,run);
        copy(last_line,original);
        last_error = "NOT_READY";
        reply(fields,"RECEIVED","-");
    }
    if (!invoke(words,response)) { reply(fields,"NACK","NOT_READY"); return; }
    if (response[0]) {
        static const char *errors[] = {"","BAD_ARG","BUSY","NOT_READY","NO_CAPACITY"};
        const char *error = response[0] <= 4 ? errors[response[0]] : "NOT_READY";
        if (changes) last_error = error;
        reply(fields,"NACK",error);
        return;
    }
    if (op == STATUS) { result_status(fields,response); return; }
    if (op == READ_EVENTS) { result_event(fields,words[1],response); return; }
    if (op == ARM) copy(active_run,run);
    if (op == RESET_RUN) {
        copy(retired[retired_count++],run);
        active_run[0] = 0;
        invalid_frames = 0;
    }
    last_error = 0;
    char *end = number(last_applied,((uint64_t)response[2]<<32)|response[1]);
    *end++ = ',';
    end = number(end,response[3]);
    *end++ = ',';
    number(end,response[4]);
    reply(fields,"APPLIED",last_applied);
}

#ifndef PRJ17_REPLAY
void run_firmware(void)
{
    UART[3] = 3;
    unsigned length = 0;
    bool discard = false;
    for (;;) {
        if (!(UART[2] & 1u)) continue;
        uint8_t byte = UART[0];
        if (byte == '\n') {
            if (!discard && length) {
                line[length] = 0;
                handle(length);
            } else ++invalid_frames;
            length = 0;
            discard = false;
        } else if (byte < 33 || byte > 126 || length >= MAX_WIRE-1) discard = true;
        else if (!discard) line[length++] = (char)byte;
    }
}
#endif
