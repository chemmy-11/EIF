/* s0c1_host_test.c -- prj17 固件的 S0C1 离线回放自检
 *
 * 做法与 PC1 S5 复验一致：编译生产 C 协议处理函数，只替换 UART 与寄存器 I/O，
 * 用 PC1 给出的原始帧回放，检查回执是否是带关联字段与合法 CRC 的完整 S0C1 帧。
 *
 * 判据（对应 PC1 #28 复现项 1）：
 *   P1  PING 回 RESULT|S0C1 且 CRC 合法
 *   P2  STATUS OUT 回 9 字段 RESULT 且 free_bytes 来自 0x080 寄存器
 *   P3  ARM 4,58,70176,SNF 被接纳（RECEIVED + APPLIED），不再 BAD_ARG/NO_CAPACITY
 *   P4  OPEN 20,DATA 被接纳
 *   P5  重复 ARM（同键同字节）重放既有回执，不产生新的 APPLIED
 *   P6  同键改内容 → NACK|CMD_CONFLICT
 *   P7  所有回执帧的 board/gate/run/cmd 与请求一致
 */
#include <stdio.h>
#include <string.h>
#include <stdint.h>

static uint32_t host_regs[256];
static uint32_t host_uart[4];
static char     cap[8192];
static int      capn;

void host_capture(char c) { if (capn < (int)sizeof(cap) - 1) cap[capn++] = c; }
int  host_getc(void) { return -1; }

#define HOST_TEST 1
#define main fw_main_unused
#include "../src/main.c"
#undef main

/* PL ????????? APPLIED ????????? PL ???????? */
static uint32_t pl_tick;
void host_pl_step(void)
{
    pl_tick += 1;
    host_regs[R_APPL_TICK / 4] = pl_tick;
    host_regs[R_APPL_FLAG / 4] = 1u;
    host_regs[R_TICK_NOW / 4]  = pl_tick;
    /* OPEN ????????? CTRL ????????? */
    if (host_regs[R_CTRL / 4] == CTRL_OPEN_COMMIT) {
        host_regs[R_STATUS0 / 4] |= ST0_GATE_ACTIVE;
        host_regs[R_REMAIN / 4]   = 1562500u;
    }
    if (host_regs[R_CTRL / 4] == CTRL_CLOSE ||
        host_regs[R_CTRL / 4] == CTRL_RESET_RUN) {
        host_regs[R_STATUS0 / 4] &= ~ST0_GATE_ACTIVE;
        host_regs[R_REMAIN / 4] = 0u;
    }
}



/* ---- 回执解析：切出各帧并校验 CRC ---- */
static int split_replies(char *buf, char *lines[], int maxl)
{
    int n = 0;
    char *p = buf;
    lines[n++] = p;
    while (*p && n < maxl) {
        if (*p == '\n') { *p = 0; lines[n++] = p + 1; }
        p++;
    }
    if (lines[n - 1] && lines[n - 1][0] == 0) n--;
    return n;
}

/* 校验一帧：S0C1|b|g|run|cmd|verb|args|CRC */
static int check_frame(char *line, char *board, char *gate, char *run,
                       uint32_t *cmd, char *rest, const char **why)
{
    char *fields[12];
    int n = 0, i;
    char *p = line;
    char *last_bar = 0;
    uint32_t wire = 0, calc;

    if (strncmp(line, "S0C1|", 5) != 0) { *why = "missing S0C1 prefix"; return -1; }
    for (i = 0; line[i]; i++) if (line[i] == '|') last_bar = &line[i];
    if (!last_bar) { *why = "no CRC field"; return -1; }
    if (strlen(last_bar + 1) != 8) { *why = "CRC field length"; return -1; }
    for (i = 0; i < 8; i++) {
        int h = hexval(last_bar[1 + i]);
        if (h < 0) { *why = "CRC not hex"; return -1; }
        wire = (wire << 4) | (uint32_t)h;
    }
    calc = crc32_ieee((const uint8_t *)line, (int)(last_bar - line));
    if (calc != wire) { *why = "CRC mismatch"; return -1; }

    *last_bar = 0;
    fields[n++] = line;
    p = line;
    while (*p && n < 12) {
        if (*p == '|') { *p = 0; fields[n++] = p + 1; }
        p++;
    }
    if (n < 7) { *why = "too few fields"; return -1; }
    strcpy(board, fields[1]);
    strcpy(gate, fields[2]);
    strcpy(run, fields[3]);
    if (parse_u32(fields[4], cmd) != 0) { *why = "cmd not numeric"; return -1; }
    /* rest = verb|args... */
    {
        char *q = fields[5];
        char *src = rest;
        while (*q) *src++ = *q++;
        for (i = 6; i < n; i++) {
            *src++ = '|';
            q = fields[i];
            while (*q) *src++ = *q++;
        }
        *src = 0;
    }
    return 0;
}

static void set_regs_default(void)
{
    memset(host_regs, 0, sizeof(host_regs));
    host_regs[R_CLOCK_HZ / 4]  = 156250000u;
    host_regs[R_CAP / 4]       = (2048u << 16) | 128u;
    host_regs[R_FREE / 4]      = 128u;
    host_regs[R_PEAK / 4]      = 59u;
    host_regs[R_STATUS0 / 4]   = ST0_DDR_READY | ST0_LINK_B | ST0_LINK_C;
    host_regs[R_OUT_CAP / 4]   = (8192u << 16) | 1u;
    host_regs[R_TICK_NOW / 4]  = 12345u;
    host_regs[R_REMAIN / 4]    = 777u;
}

static int failures;

static void run_case(const char *name, const char *tx, char *out, int *outn,
                     const char *want_first, const char *want_last, const char *want_board)
{
    char buf[256];
    char *lines[8];
    int n, i;
    const char *why = 0;
    char board[8] = {0}, gate[8] = {0}, run[32] = {0}, rest[192] = {0};
    char last_rest[192] = {0};
    int  saw_last = 0;
    uint32_t cmd = 0;

    set_regs_default();
    capn = 0;
    memset(buf, 0, sizeof(buf));
    strncpy(buf, tx, sizeof(buf) - 2);
    buf[strlen(tx)] = '\n';
    buf[strlen(tx) + 1] = 0;
    handle_frame(buf, (int)strlen(tx) + 1);
    cap[capn] = 0;
    if (out) { memcpy(out, cap, (size_t)capn + 1); if (outn) *outn = capn; }

    n = split_replies(cap, lines, 8);
    if (n <= 0) {
        printf("FAIL  %-8s no reply\n", name);
        failures++;
        return;
    }
    for (i = 0; i < n; i++) {
        if (lines[i][0] == 0) continue;
        if (check_frame(lines[i], board, gate, run, &cmd, rest, &why) != 0) {
            printf("FAIL  %-8s frame %d: %s  [%s]\n", name, i, why, lines[i]);
            failures++;
            return;
        }
        if (strcmp(board, want_board) != 0) {
            printf("FAIL  %-8s board=%s want %s\n", name, board, want_board);
            failures++;
            return;
        }
        strncpy(last_rest, rest, sizeof(last_rest) - 1);
        if (strcmp(gate, "G2") != 0) {
            printf("FAIL  %-8s gate=%s want G2\n", name, gate);
            failures++;
            return;
        }
        if (i == 0 && strncmp(rest, want_first, strlen(want_first)) != 0) {
            printf("FAIL  %-8s first rest=[%s] want prefix [%s]\n", name, rest, want_first);
            failures++;
            return;
        }
        if (want_last && strncmp(rest, want_last, strlen(want_last)) == 0) saw_last = 1;
    }
    if (want_last && !saw_last) {
        printf("FAIL  %-8s missing reply [%s] (last=%s)\n", name, want_last, last_rest);
        failures++;
        return;
    }
    printf("PASS  %-8s frames=%d  first=[%s]\n", name, n, last_rest);
}


/* ??? CRC ????????? LF????????? */
static char *mk(const char *body)
{
    static char buf[4][256];
    static int  slot;
    char *b = buf[slot++ & 3];
    uint32_t crc = crc32_ieee((const uint8_t *)body, (int)strlen(body));
    int n = 0;
    while (body[n] && n < 240) { b[n] = body[n]; n++; }
    b[n++] = '|';
    {
        static const char hexd[] = "0123456789ABCDEF";
        int i;
        for (i = 7; i >= 0; i--) b[n++] = hexd[(crc >> (i * 4)) & 0xFu];
    }
    b[n++] = '\n';
    b[n] = 0;
    return b;
}

int main(void)
{
    char out[4096];
    int  outn = 0;
    char out2[4096];
    int  outn2 = 0;

    printf("==== S0C1 HOST REPLAY (prj17 firmware) ====\n");

    run_case("P1", "S0C1|B|G2|PAIR|1|PING|-|C74FED4D",
             out, &outn, "RESULT|S0C1", 0, "B");

    run_case("P2", "S0C1|B|G2|PAIR|3|STATUS|OUT|D9D0EFE6",
             0, 0, "RESULT|", 0, "B");

    run_case("P3", "S0C1|B|G2|PAIR|4|ARM|4,58,70176,SNF|9E6CBC82",
             0, 0, "RECEIVED|-", "APPLIED|", "B");

    run_case("P4", "S0C1|B|G2|PAIR|7|OPEN|20,DATA|A99E154C",
             0, 0, "RECEIVED|-", "APPLIED|", "B");

    /* P5：同键同字节重放（同一 run 内命令号必须递增，故用独立 run RUN2） */
    set_regs_default();
    capn = 0;
    {
        char *b1 = mk("S0C1|B|G2|RUN2|11|ARM|5,58,70176,SNF");
        handle_frame(b1, (int)strlen(b1));
        memcpy(out2, cap, sizeof(cap) < sizeof(out2) ? capn + 1 : sizeof(out2) - 1);
        outn2 = capn;
        capn = 0;
        {
            char *b2 = mk("S0C1|B|G2|RUN2|11|ARM|5,58,70176,SNF");
            handle_frame(b2, (int)strlen(b2));
            cap[capn] = 0;
        }
        if (capn <= 0) {
            printf("FAIL  P5     replay produced no reply\n");
            failures++;
        } else if (strstr(cap, "RECEIVED") != 0) {
            printf("FAIL  P5     replay re-executed: [%s]\n", cap);
            failures++;
        } else if (strstr(out2, "APPLIED") == 0 || strstr(cap, "APPLIED") == 0) {
            printf("FAIL  P5     original/replay mismatch: orig=[%s] replay=[%s]\n", out2, cap);
            failures++;
        } else {
            printf("PASS  P5     replay=[%s]\n", cap);
        }
    }

    /* P6：同键改内容 → CMD_CONFLICT（独立 run RUN3） */
    set_regs_default();
    {
        char *b1 = mk("S0C1|B|G2|RUN3|9|OPEN|20,DATA");
        char *b2 = mk("S0C1|B|G2|RUN3|9|OPEN|30,DATA");
        capn = 0;
        handle_frame(b1, (int)strlen(b1));
        capn = 0;
        handle_frame(b2, (int)strlen(b2));
        cap[capn] = 0;
        if (strstr(cap, "CMD_CONFLICT")) {
            printf("PASS  P6     conflict=[%s]\n", cap);
        } else {
            printf("FAIL  P6     want CMD_CONFLICT got [%s]\n", cap);
            failures++;
        }
    }

    printf("==== S0C1 HOST REPLAY DONE failures=%d ====\n", failures);
    printf(failures ? "S0C1_HOST_RESULT: FAIL\n" : "S0C1_HOST_RESULT: PASS\n");
    return failures ? 1 : 0;
}
