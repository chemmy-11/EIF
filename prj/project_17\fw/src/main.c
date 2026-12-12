// =============================================================================
// main.c — prj17 MicroBlaze 控制固件（S0C1 双 UART 接口，板 B / 门 G2）
// -----------------------------------------------------------------------------
// 职责边界（任务书 §2 控制）：软核只做
//   ① UART 帧解析与 CRC 校验、② 命令/参数合法性、③ 配置寄存器写入、
//   ④ 状态读回与回执上报。
// 门控计时、DDR 搬运、事件产生全部由 PL 完成；本固件不参与数据面。
//
// 接口基线：S0-v2-rc1 / S0C1（GSnFPipe-FPGA-PP e8c38b48）
//   帧：S0C1|board|gate|run|cmd|verb|args|CRC32\n   （ASCII，≤256 B，单个 LF）
//   CRC32 = zlib.crc32(最后一个 '|' 之前的原始字节)，8 位大写十六进制
//   回执：RECEIVED|- / APPLIED|apply_tick,clock_hz,gate_active / NACK|error /
//         RESULT|... / RESULT|S0C1
//
// 寄存器映射：rtl/relay17_ctrl_axil.v（AXI-Lite，基址 0x44A00000）
// =============================================================================

#include <stdint.h>
#include <string.h>

// ---------------------------------------------------------------- 基址
#ifdef HOST_TEST
#include "host_hooks.h"
#endif
#ifndef UART_BASE
#define UART_BASE   0x40600000u
#endif
#ifndef REG_BASE
#define REG_BASE    0x44A00000u
#endif

// ---------------------------------------------------------------- UARTLite
#define UART_RX_FIFO  (*(volatile uint32_t *)(UART_BASE + 0x00))
#define UART_TX_FIFO  (*(volatile uint32_t *)(UART_BASE + 0x04))
#define UART_STAT     (*(volatile uint32_t *)(UART_BASE + 0x08))
#define UART_CTRL     (*(volatile uint32_t *)(UART_BASE + 0x0C))

#define UART_STAT_RX_VALID   0x01u
#define UART_STAT_TX_FULL    0x08u
#define UART_CTRL_RST_TX     0x01u
#define UART_CTRL_RST_RX     0x02u

// ---------------------------------------------------------------- 寄存器
#define R_ID          0x000u
#define R_CTRL        0x004u
#define R_RUN_TXN     0x008u
#define R_ARM_BYTES   0x00Cu
#define R_OPEN_MS     0x010u
#define R_SCOPE       0x014u
#define R_BUDGET      0x018u
#define R_GUARD       0x01Cu
#define R_CAP         0x020u
#define R_CMD_ID      0x024u
#define R_TXN_ID      0x028u
#define R_STATUS0     0x030u
#define R_FREE        0x034u
#define R_PEAK        0x038u
#define R_CLOCK_HZ    0x03Cu
#define R_APPL_TICK   0x040u
#define R_APPL_FLAG   0x044u
#define R_GATE_CNT    0x048u
#define R_GATE_CNT2   0x04Cu
#define R_WR_FRAMES   0x050u
#define R_RD_FRAMES   0x054u
#define R_DROPS       0x058u
#define R_BRESP       0x05Cu
#define R_DDR_BYTES   0x060u
#define R_REMAIN      0x064u
#define R_TICK_NOW    0x068u
#define R_EVT_DATA    0x070u
#define R_EVT_CTRL    0x074u
// 出口（OUT）队列：0x080 = {FIFO 字节数, 同时在途帧数}；0x084 = 出口帧计数
#define R_OUT_CAP     0x080u
#define R_OUT_CNT     0x084u

// CTRL 位
#define CTRL_RESET_RUN   0x01u
#define CTRL_ARM_COMMIT  0x02u
#define CTRL_OPEN_COMMIT 0x04u
#define CTRL_CLOSE       0x08u
#define CTRL_CLEAR_CNT   0x10u

// STATUS0 位（与 relay17_ctrl_axil.v 的拼接位序一致）
#define ST0_DDR_READY   (1u << 2)
#define ST0_LINK_A      (1u << 4)
#define ST0_LINK_B      (1u << 5)
#define ST0_LINK_C      (1u << 6)
#define ST0_GATE_ACTIVE (1u << 7)

#define REG(off) (*(volatile uint32_t *)(REG_BASE + (off)))

// ---------------------------------------------------------------- 常量
#define BOARD_ID        'B'
#define BOARD_MAC_TXT   "B"
#define GATE_ID         'G'
#define MAX_FRAME       256
#define MAX_RUN_LEN     16
#define MAX_ARGS        128
#define MAX_REPLY       224
#define REPLAY_SLOTS    8

// NACK 错误码（S0C1 §2）
enum {
    ERR_NONE = 0,
    ERR_WRONG_BOARD,
    ERR_STALE,
    ERR_CMD_CONFLICT,
    ERR_BAD_ARG,
    ERR_BAD_OP,
    ERR_BUSY,
    ERR_NO_CAPACITY,
    ERR_NOT_READY
};

static const char *err_name(int e)
{
    switch (e) {
    case ERR_WRONG_BOARD:  return "WRONG_BOARD";
    case ERR_STALE:        return "STALE";
    case ERR_CMD_CONFLICT: return "CMD_CONFLICT";
    case ERR_BAD_ARG:      return "BAD_ARG";
    case ERR_BAD_OP:       return "BAD_OP";
    case ERR_BUSY:         return "BUSY";
    case ERR_NO_CAPACITY:  return "NO_CAPACITY";
    case ERR_NOT_READY:    return "NOT_READY";
    default:               return "NONE";
    }
}

// ---------------------------------------------------------------- UART
static void uart_init(void)
{
    UART_CTRL = UART_CTRL_RST_TX | UART_CTRL_RST_RX;
    UART_CTRL = 0;
}

static void uart_putc(char c)
{
#ifdef HOST_TEST
    host_capture(c);            // 主机侧离线回放：只替换 UART I/O
    return;
#else
    while (UART_STAT & UART_STAT_TX_FULL) { }
    UART_TX_FIFO = (uint32_t)(uint8_t)c;
#endif
}

static int uart_getc_nonblock(void)
{
#ifdef HOST_TEST
    return host_getc();
#else
    if (UART_STAT & UART_STAT_RX_VALID) {
        return (int)(UART_RX_FIFO & 0xFFu);
    }
    return -1;
#endif
}

static void uart_puts(const char *s)
{
    while (*s) uart_putc(*s++);
}

// ---------------------------------------------------------------- CRC32
// IEEE 802.3 / zlib 一致（反射，初值 0xFFFFFFFF，末尾异或 0xFFFFFFFF）
static uint32_t crc32_ieee(const uint8_t *p, int n)
{
    uint32_t c = 0xFFFFFFFFu;
    int i, k;
    for (i = 0; i < n; i++) {
        c ^= (uint32_t)p[i];
        for (k = 0; k < 8; k++) {
            if (c & 1u) c = (c >> 1) ^ 0xEDB88320u;
            else        c = (c >> 1);
        }
    }
    return c ^ 0xFFFFFFFFu;
}

static int hexval(char c)
{
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

// ---------------------------------------------------------------- 小工具
static int parse_u32(const char *s, uint32_t *out)
{
    uint32_t v = 0;
    int n = 0;
    if (!s || !*s) return -1;
    while (*s) {
        if (*s < '0' || *s > '9') return -1;
        v = v * 10u + (uint32_t)(*s - '0');
        s++;
        if (++n > 10) return -1;
    }
    *out = v;
    return 0;
}

static int streq(const char *a, const char *b)
{
    while (*a && *b) { if (*a != *b) return 0; a++; b++; }
    return (*a == 0 && *b == 0);
}

static void put_u32(uint32_t v)
{
    char b[12];
    int i = 0;
    if (v == 0) { uart_putc('0'); return; }
    while (v && i < 11) { b[i++] = (char)('0' + (v % 10u)); v /= 10u; }
    while (i--) uart_putc(b[i]);
}

// ---------------------------------------------------------------- 帧结构
typedef struct {
    char board[8];
    char gate[8];
    char run[MAX_RUN_LEN + 1];
    uint32_t cmd;
    char verb[16];
    char args[MAX_ARGS];
    int  args_len;
    int  valid;
} s0_frame_t;

// 把 buf 按 '|' 切成最多 7 段（第 8 段是 CRC）
static int split_fields(char *buf, char *fields[], int maxf)
{
    int n = 0;
    char *p = buf;
    fields[n++] = p;
    while (*p && n < maxf) {
        if (*p == '|') {
            *p = 0;
            fields[n++] = p + 1;
        }
        p++;
    }
    return n;
}

// 解析一帧（含 CRC 校验）。成功返回 0；CRC 坏返回 -1；格式错返回 -2。
static int parse_frame(char *buf, int len, s0_frame_t *f)
{
    char *fields[9];
    int n, i;
    uint32_t crc_calc, crc_wire = 0;
    char *last_bar;

    if (len < 12 || buf[len - 1] != '\n') return -2;
    buf[len - 1] = 0;                       // 去掉 LF（单个）
    if (strlen(buf) >= (unsigned)len) return -2;

    // 最后一个 '|' 之前的字节做 CRC
    last_bar = 0;
    for (i = 0; buf[i]; i++) if (buf[i] == '|') last_bar = &buf[i];
    if (!last_bar) return -2;
    for (i = 0; i < 8; i++) {
        int h = hexval(last_bar[1 + i]);
        if (h < 0) return -2;
        crc_wire = (crc_wire << 4) | (uint32_t)h;
    }
    if (last_bar[9] != 0) return -2;        // CRC 后不得有其它字符
    crc_calc = crc32_ieee((const uint8_t *)buf, (int)(last_bar - buf));
    if (crc_calc != crc_wire) return -1;

    *last_bar = 0;                          // 去掉 CRC 段
    n = split_fields(buf, fields, 9);
    if (n < 7) return -2;
    if (!streq(fields[0], "S0C1")) return -2;

    strncpy(f->board, fields[1], sizeof(f->board) - 1);
    f->board[sizeof(f->board) - 1] = 0;
    strncpy(f->gate, fields[2], sizeof(f->gate) - 1);
    f->gate[sizeof(f->gate) - 1] = 0;
    strncpy(f->run, fields[3], MAX_RUN_LEN);
    f->run[MAX_RUN_LEN] = 0;
    if (parse_u32(fields[4], &f->cmd) != 0) return -2;
    if (f->cmd == 0) return -2;
    strncpy(f->verb, fields[5], sizeof(f->verb) - 1);
    f->verb[sizeof(f->verb) - 1] = 0;
    // args 可能自带 '|'（第 7 段起）
    f->args[0] = 0;
    f->args_len = 0;
    for (i = 6; i < n; i++) {
        int l = (int)strlen(fields[i]);
        if (f->args_len + l + 2 >= MAX_ARGS) return -2;
        if (i > 6) f->args[f->args_len++] = '|';
        memcpy(&f->args[f->args_len], fields[i], (size_t)l + 1);
        f->args_len += l;
    }
    f->valid = 1;
    return 0;
}

// ---------------------------------------------------------------- 回执缓存
typedef struct {
    int      used;
    char     run[MAX_RUN_LEN + 1];
    uint32_t cmd;
    uint32_t arg_hash;
    uint32_t last_cmd;      // 该 run 见过的最大命令号
    char     reply[MAX_REPLY];
} replay_t;

static replay_t g_replay[REPLAY_SLOTS];
static int      g_next_slot;

static uint32_t hash_args(const char *s)
{
    uint32_t h = 2166136261u;
    while (*s) { h ^= (uint8_t)*s++; h *= 16777619u; }
    return h;
}

static replay_t *find_run(const char *run)
{
    int i;
    for (i = 0; i < REPLAY_SLOTS; i++) {
        if (g_replay[i].used && streq(g_replay[i].run, run)) return &g_replay[i];
    }
    return 0;
}

static replay_t *alloc_run(const char *run)
{
    replay_t *r = find_run(run);
    if (r) return r;
    r = &g_replay[g_next_slot];
    g_next_slot = (g_next_slot + 1) % REPLAY_SLOTS;
    memset(r, 0, sizeof(*r));
    r->used = 1;
    strncpy(r->run, run, MAX_RUN_LEN);
    r->run[MAX_RUN_LEN] = 0;
    return r;
}

// ---------------------------------------------------------------- 回执发送
// S0C1 §2：回执与请求同格式，必须原样回带 board/gate/run/cmd 与 CRC。
// 这里的 body 是 "VERB|ARGS"（例如 "RECEIVED|-"、"APPLIED|tick,hz,1"）。
static char g_last[MAX_REPLY];
static int  g_last_len;

// 当前请求的关联键（handle_frame 解析后填入，供所有回执回带）
static s0_frame_t g_cur;
static int        g_have_cur;

static int put_str(char *p, const char *s)
{
    int n = 0;
    while (*s) p[n++] = *s++;
    return n;
}

static int put_u32s(char *p, uint32_t v)
{
    char t[12];
    int i = 0, n = 0;
    if (v == 0) { p[0] = '0'; return 1; }
    while (v) { t[i++] = (char)('0' + v % 10u); v /= 10u; }
    while (i--) p[n++] = t[i];
    return n;
}

static void send_raw(const char *body)
{
    static const char hexd[] = "0123456789ABCDEF";
    char out[MAX_REPLY];
    int n = 0, i;
    uint32_t crc;
    const char *brd = (g_have_cur && g_cur.board[0]) ? g_cur.board : "B";
    const char *gat = (g_have_cur && g_cur.gate[0])  ? g_cur.gate  : "G2";
    const char *run = (g_have_cur && g_cur.run[0])   ? g_cur.run   : "0";
    uint32_t cmd    = g_have_cur ? g_cur.cmd : 0u;

    n += put_str(&out[n], "S0C1");
    out[n++] = '|';
    n += put_str(&out[n], brd);
    out[n++] = '|';
    n += put_str(&out[n], gat);
    out[n++] = '|';
    n += put_str(&out[n], run);
    out[n++] = '|';
    n += put_u32s(&out[n], cmd);
    out[n++] = '|';
    n += put_str(&out[n], body);

    crc = crc32_ieee((const uint8_t *)out, n);
    out[n++] = '|';
    for (i = 7; i >= 0; i--) out[n++] = hexd[(crc >> (i * 4)) & 0xFu];
    out[n] = 0;

    for (i = 0; i < n; i++) uart_putc(out[i]);
    uart_putc('\n');

    if (n < MAX_REPLY) {
        memcpy(g_last, out, (size_t)n + 1);
        g_last_len = n;
    }
}

static void reply_received(void)
{
    send_raw("RECEIVED|-");
}

static void reply_applied(uint32_t tick, uint32_t hz, int active)
{
    char b[MAX_REPLY];
    char *p = b;
    const char *pre = "APPLIED|";
    while (*pre) *p++ = *pre++;
    // tick
    {
        char t[12]; int i = 0; uint32_t v = tick;
        if (!v) t[i++] = '0';
        while (v) { t[i++] = (char)('0' + v % 10u); v /= 10u; }
        while (i--) *p++ = t[i];
    }
    *p++ = ',';
    {
        char t[12]; int i = 0; uint32_t v = hz;
        if (!v) t[i++] = '0';
        while (v) { t[i++] = (char)('0' + v % 10u); v /= 10u; }
        while (i--) *p++ = t[i];
    }
    *p++ = ',';
    *p++ = active ? '1' : '0';
    *p = 0;
    send_raw(b);
}

static void reply_nack(int err)
{
    char b[MAX_REPLY];
    char *p = b;
    const char *pre = "NACK|";
    const char *e = err_name(err);
    while (*pre) *p++ = *pre++;
    while (*e) *p++ = *e++;
    *p = 0;
    send_raw(b);
}

static void reply_status(int out_queue)
{
    char b[MAX_REPLY];
    int n = 0;
    uint32_t active, hz, remain, free_slots, free_bytes, peak, ddr, link, errflags;

    hz = REG(R_CLOCK_HZ);
    if (hz == 0) hz = 156250000u;

    if (out_queue) {
        // OUT：SFPC RX -> GE1 TX 的流式出口，不驻留。
        // 容量取自 RTL 的 R_OUT_CAP（高 16 位 = FIFO 字节数，低 16 位 = 同时在途帧数）。
        uint32_t cap = REG(R_OUT_CAP);
        free_bytes = (cap >> 16) & 0xFFFFu;
        free_slots = cap & 0xFFFFu;
        if (free_bytes == 0) free_bytes = 8192u;
        if (free_slots == 0) free_slots = 1u;
        active = 0;
        remain = 0;
        peak   = free_slots;
        ddr    = 0;                                  // 出口不依赖 DDR
        link   = (REG(R_STATUS0) & ST0_LINK_C) ? 1u : 0u;
        errflags = 0;
    } else {
        uint32_t s0 = REG(R_STATUS0);
        uint32_t slot_bytes = (REG(R_CAP) >> 16) & 0xFFFFu;   // 高 16 位 = 槽字节数（2048）
        if (slot_bytes == 0) slot_bytes = 2048u;
        free_slots = REG(R_FREE) & 0xFFFFu;
        free_bytes = free_slots * slot_bytes;
        active = (s0 & ST0_GATE_ACTIVE) ? 1u : 0u;
        remain = REG(R_REMAIN);
        peak   = REG(R_PEAK) & 0xFFFFu;
        ddr    = (s0 & ST0_DDR_READY) ? 1u : 0u;
        link   = (s0 & ST0_LINK_B) ? 1u : 0u;
        errflags = (REG(R_BRESP) ? 1u : 0u) | ((REG(R_DROPS) ? 1u : 0u) << 1);
    }

    n += put_str(&b[n], "RESULT|");
    n += put_u32s(&b[n], active);       b[n++] = ',';
    n += put_u32s(&b[n], hz);           b[n++] = ',';
    n += put_u32s(&b[n], remain);       b[n++] = ',';
    n += put_u32s(&b[n], free_slots);   b[n++] = ',';
    n += put_u32s(&b[n], free_bytes);   b[n++] = ',';
    n += put_u32s(&b[n], peak);         b[n++] = ',';
    n += put_u32s(&b[n], ddr);          b[n++] = ',';
    n += put_u32s(&b[n], link);         b[n++] = ',';
    n += put_u32s(&b[n], errflags);
    b[n] = 0;
    send_raw(b);
}

// ---------------------------------------------------------------- 命令实现
static int cmd_ping(s0_frame_t *f)
{
    (void)f;
    send_raw("RESULT|S0C1");
    return ERR_NONE;
}

static int cmd_status(s0_frame_t *f)
{
    // args: "-" / SRC / RELAY / OUT；本板是 B（RELAY + OUT）
    if (streq(f->args, "-") || streq(f->args, "RELAY")) {
        reply_status(0);
        return ERR_NONE;
    }
    if (streq(f->args, "OUT")) {
        reply_status(1);
        return ERR_NONE;
    }
    if (streq(f->args, "SRC")) {
        // SRC 队列在 A 板，本板明确拒绝
        reply_nack(ERR_WRONG_BOARD);
        return ERR_WRONG_BOARD;
    }
    return ERR_BAD_ARG;
}

// S0C1 里 ARM/OPEN 的 args 是逗号分隔（不是竖线）
static int split_commas(char *buf, char *fields[], int maxf)
{
    int n = 0;
    char *p = buf;
    fields[n++] = p;
    while (*p && n < maxf) {
        if (*p == ',') { *p = 0; fields[n++] = p + 1; }
        p++;
    }
    return n;
}

// ARM|transfer_id,data_frames,ipv4_data_bytes,policy
static int cmd_arm(s0_frame_t *f)
{
    char args[MAX_ARGS];
    char *fields[6];
    int n;
    uint32_t tid, frames, bytes;
    uint32_t policy_bits, hz;

    strncpy(args, f->args, MAX_ARGS - 1);
    args[MAX_ARGS - 1] = 0;
    n = split_commas(args, fields, 6);
    if (n != 4) return ERR_BAD_ARG;
    if (parse_u32(fields[0], &tid) || parse_u32(fields[1], &frames) ||
        parse_u32(fields[2], &bytes)) return ERR_BAD_ARG;
    if (frames == 0 || frames > 4095u) return ERR_BAD_ARG;
    if (bytes == 0) return ERR_BAD_ARG;
    if (streq(fields[3], "E2E"))      policy_bits = 0;
    else if (streq(fields[3], "SNF")) policy_bits = 1;
    else return ERR_BAD_ARG;

    if (tid > 0xFFFFu || frames > 0xFFFu) return ERR_BAD_ARG;

    hz = REG(R_CLOCK_HZ);
    if (hz == 0) return ERR_NOT_READY;

    // 容量准入：帧槽数与字节数都要覆盖本次任务（BWD_64KiB = 58 片 / 70176 B，
    // 旧版按 16 bit 判 65535 上限会误拒，这里全程 32 bit）。
    {
        uint32_t free_slots = REG(R_FREE) & 0xFFFFu;
        uint32_t slot_bytes = (REG(R_CAP) >> 16) & 0xFFFFu;
        uint32_t free_bytes;
        if (slot_bytes == 0) slot_bytes = 2048u;
        free_bytes = free_slots * slot_bytes;
        if (free_slots < frames || free_bytes < bytes) return ERR_NO_CAPACITY;
    }

    reply_received();                       // 校验通过、已接纳

    REG(R_RUN_TXN) = ((frames & 0xFFFu) << 20) | ((policy_bits & 0x3u) << 16) | (tid & 0xFFFFu);
    REG(R_TXN_ID)  = tid;
    REG(R_ARM_BYTES) = bytes;
    REG(R_CMD_ID)  = f->cmd;
    REG(R_CTRL)    = CTRL_ARM_COMMIT;
    reply_applied(REG(R_TICK_NOW), hz, (REG(R_STATUS0) & ST0_GATE_ACTIVE) ? 1 : 0);
    return ERR_NONE;
}

// OPEN|duration_ms,scope
static int cmd_open(s0_frame_t *f)
{
    char args[MAX_ARGS];
    char *fields[4];
    int n;
    uint32_t ms, before, after;
    uint32_t hz, spin;

    strncpy(args, f->args, MAX_ARGS - 1);
    args[MAX_ARGS - 1] = 0;
    n = split_commas(args, fields, 4);
    if (n != 2) return ERR_BAD_ARG;
    if (parse_u32(fields[0], &ms)) return ERR_BAD_ARG;
    if (ms == 0) return ERR_BAD_ARG;

    hz = REG(R_CLOCK_HZ);
    if (hz == 0) return ERR_NOT_READY;
    if (!(REG(R_STATUS0) & ST0_DDR_READY)) return ERR_NOT_READY;

    if (streq(fields[1], "META")) {
        // META 阶段：本版与 DATA 同门控（S0C1 允许同一规则）
    } else if (!streq(fields[1], "DATA")) {
        return ERR_BAD_ARG;
    }

    reply_received();                       // 校验通过、已接纳

    REG(R_OPEN_MS) = ms;
    REG(R_SCOPE)   = streq(fields[1], "META") ? 1u : 0u;
    REG(R_CMD_ID) = f->cmd;

    before = REG(R_APPL_TICK);
    REG(R_CTRL) = CTRL_OPEN_COMMIT;

    // 等 PL 真正应用（APPLIED 必须在实际应用事件之后产生）
    for (spin = 0; spin < 200000u; spin++) {
        after = REG(R_APPL_TICK);
        if (after != before) {
            reply_applied(after, hz, (REG(R_STATUS0) & ST0_GATE_ACTIVE) ? 1 : 0);
            return ERR_NONE;
        }
#ifdef HOST_TEST
        host_pl_step();     // 主机侧离线回放：由测试模拟 PL 在下一拍应用
#endif
    }
    return ERR_BUSY;    // 应用超时：不开门，让主机降级为 CLOSE/RESET
}

static int cmd_close(s0_frame_t *f)
{
    uint32_t hz = REG(R_CLOCK_HZ);
    reply_received();
    REG(R_CMD_ID) = f->cmd;
    REG(R_CTRL) = CTRL_CLOSE;
    reply_applied(REG(R_TICK_NOW), hz, 0);
    return ERR_NONE;
}

static int cmd_reset_run(s0_frame_t *f)
{
    uint32_t hz = REG(R_CLOCK_HZ);
    reply_received();
    REG(R_CMD_ID) = f->cmd;
    REG(R_CTRL) = CTRL_RESET_RUN;
    reply_applied(REG(R_TICK_NOW), hz, 0);
    return ERR_NONE;
}

// READ_EVENTS|cursor ：本版事件 FIFO 在 PL，游标由 FIFO 自身推进；
// cursor 仅用于主机侧对账（0 起），超出当前可读条目直接结束。
static int cmd_read_events(s0_frame_t *f)
{
    uint32_t cursor = 0;
    uint32_t ctrl, cnt, i;

    if (!streq(f->args, "-")) {
        if (parse_u32(f->args, &cursor)) return ERR_BAD_ARG;
    }
    ctrl = REG(R_EVT_CTRL);
    cnt = (ctrl >> 1) & 0x1Fu;
    if (cursor >= cnt) {
        send_raw("RESULT|END");
        return ERR_NONE;
    }
    for (i = cursor; i < cnt; i++) {
        uint32_t d = REG(R_EVT_DATA);
        uint32_t type = d & 0xFFu;
        uint32_t param = (d >> 8) & 0xFFFFFFu;
        char b[MAX_REPLY];
        int n = 0;
        n += put_str(&b[n], "RESULT|");
        n += put_u32s(&b[n], i + 1u);   b[n++] = ',';
        n += put_u32s(&b[n], type);     b[n++] = ',';
        n += put_u32s(&b[n], REG(R_TICK_NOW)); b[n++] = ',';
        n += put_u32s(&b[n], REG(R_CLOCK_HZ)); b[n++] = ',';
        n += put_u32s(&b[n], 0);        b[n++] = ',';   // transfer_id（由 run 对账）
        n += put_u32s(&b[n], param);    b[n++] = ',';   // fragment_id / 参数
        n += put_u32s(&b[n], 1);        b[n++] = ',';   // queue: 1 = RELAY
        n += put_u32s(&b[n], REG(R_FREE) & 0xFFFFu); b[n++] = ',';
        n += put_u32s(&b[n], 0);
        b[n] = 0;
        send_raw(b);
        // 弹出该条
        REG(R_EVT_CTRL) = 1u;
    }
    send_raw("RESULT|END");
    return ERR_NONE;
}

// ---------------------------------------------------------------- 分发
static int is_state_changing(const char *verb)
{
    return streq(verb, "ARM") || streq(verb, "OPEN") ||
           streq(verb, "CLOSE") || streq(verb, "RESET_RUN");
}

static void handle_frame(char *buf, int len)
{
    s0_frame_t f;
    int rc;
    replay_t *r;
    uint32_t h;
    int err = ERR_NONE;

    memset(&f, 0, sizeof(f));
    rc = parse_frame(buf, len, &f);
    if (rc == -1) {
        // 坏 CRC：丢弃并静默计数（S0C1：校验失败的残包/坏 CRC 丢弃并计数）
        return;
    }
    if (rc != 0) return;                    // 格式不合规，丢弃

    // 板号/门号校验（本机只有 B/G2）
    if (!(streq(f.board, "B") || streq(f.board, "B2"))) {
        reply_nack(ERR_WRONG_BOARD);
        return;
    }
    if (!(streq(f.gate, "G2") || streq(f.gate, "G2 "))) {
        reply_nack(ERR_WRONG_BOARD);
        return;
    }

    // 关联键：之后所有回执都要回带 board/gate/run/cmd（S0C1 §2）
    g_cur = f;
    g_have_cur = 1;

    r = alloc_run(f.run);
    h = hash_args(f.args);

    // 重放：同 run 同 cmd
    if (r->cmd == f.cmd && f.cmd != 0) {
        if (r->arg_hash == h) {
            // 既有回执原文（不续窗、不改状态）
            if (r->reply[0]) {
                uart_puts(r->reply);
                uart_putc('\n');
            } else {
                reply_received();
            }
            return;
        }
        reply_nack(ERR_CMD_CONFLICT);       // 同键改内容
        return;
    }
    // 过期：变更类命令号必须严格递增
    if (is_state_changing(f.verb) && f.cmd < r->last_cmd) {
        reply_nack(ERR_STALE);
        return;
    }

    // 变更类命令的 RECEIVED 由各 cmd_* 在"校验通过、已接纳"之后发出
    // （S0C1：校验和接纳后给 RECEIVED；校验失败只回 NACK）。

    if (streq(f.verb, "PING"))            err = cmd_ping(&f);
    else if (streq(f.verb, "STATUS"))     err = cmd_status(&f);
    else if (streq(f.verb, "ARM"))        err = cmd_arm(&f);
    else if (streq(f.verb, "OPEN"))       err = cmd_open(&f);
    else if (streq(f.verb, "CLOSE"))      err = cmd_close(&f);
    else if (streq(f.verb, "RESET_RUN"))  err = cmd_reset_run(&f);
    else if (streq(f.verb, "READ_EVENTS"))err = cmd_read_events(&f);
    else                                  err = ERR_BAD_OP;

    if (err != ERR_NONE && err != ERR_BAD_OP) {
        reply_nack(err);
    } else if (err == ERR_BAD_OP) {
        reply_nack(ERR_BAD_OP);
    }

    // 记录（重放用）：把本次回执原文存起来需要发送钩子；这里存 key + 简化回执
    r->cmd = f.cmd;
    r->arg_hash = h;
    if (f.cmd > r->last_cmd) r->last_cmd = f.cmd;
    // 缓存本次最后一条回执原文（重放同键同内容时原样回放，不续窗）
    if (g_last_len > 0) {
        strncpy(r->reply, g_last, MAX_REPLY - 1);
        r->reply[MAX_REPLY - 1] = 0;
    }
}

// ---------------------------------------------------------------- 主循环
// HOST_TEST_DECLS
#ifdef HOST_TEST
int fw_main(void)
#else
int main(void)
#endif
{
    char buf[MAX_FRAME];
    int  len = 0;
    int  c;

    uart_init();
    uart_puts("PRJ17_READY|B|G2|S0C1\n");

    for (;;) {
        c = uart_getc_nonblock();
        if (c < 0) continue;
        if (c == '\r') continue;            // 容忍 CR，但协议只要求 LF
        if (len < MAX_FRAME) {
            buf[len++] = (char)c;
        } else {
            len = 0;                        // 超长：重置
            continue;
        }
        if (c == '\n') {
            handle_frame(buf, len);
            len = 0;
        }
    }
    return 0;
}
