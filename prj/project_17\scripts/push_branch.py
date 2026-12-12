#!/usr/bin/env python3
"""把 prj/project_17 源码作为独立分支推到 chemmy-11/EIF（不触碰 master）。

无 git CLI 环境下的等价实现：GitHub Git Data API（blob -> tree -> commit -> ref）。
只新增 refs/heads/<branch>，不修改 master、不删除任何东西。
"""
import base64
import json
import os
import sys
import urllib.request

REPO = "ljh888666/EIF"          # ??????? push??? chemmy-11/EIF ??
BRANCH = "prj17-as3-pc2-20261212"
TOKEN_FILE = os.path.expanduser(r"~\AppData\Roaming\..\.dsh\secrets\github_token")
TOKEN_FILE = r"C:\Users\ljh\.dsh\secrets\github_token"
PRJ_ROOT = r"D:\fpga\as3\eif\prj\project_17"
REPO_PATH_PREFIX = "prj/project_17"
EXCLUDE_DIRS = {"out", "vivado", "ref", ".Xil"}


def token():
    with open(TOKEN_FILE, "r", encoding="utf-8") as f:
        return f.read().strip()


def api(method, path, payload=None, tok=None):
    url = "https://api.github.com" + path
    data = None
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", "Bearer " + tok)
    req.add_header("Accept", "application/vnd.github+json")
    req.add_header("X-GitHub-Api-Version", "2022-11-28")
    if data:
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, timeout=90) as resp:
        body = resp.read().decode("utf-8")
        return json.loads(body) if body.strip() else {}


def collect():
    out = []
    for dirpath, dirnames, files in os.walk(PRJ_ROOT):
        dirnames[:] = [d for d in dirnames if d not in EXCLUDE_DIRS]
        for f in sorted(files):
            if f.endswith((".bit", ".dcp", ".rpt", ".log", ".jou", ".wdb", ".pb", ".zip")):
                continue
            full = os.path.join(dirpath, f)
            rel = os.path.relpath(full, PRJ_ROOT).replace("\\", "/")
            out.append((os.path.join(REPO_PATH_PREFIX, rel), full))
    return out


def main():
    tok = token()
    files = collect()
    print("FILES %d" % len(files))

    # ?**?? master ???**????? PR ?????? prj/project_17
    UPSTREAM_BASE = "9dc12146ef37a2c59b617f899736691021096d2b"
    base_sha = UPSTREAM_BASE
    print("BASE %s" % base_sha)

    tree = []
    for repo_path, full in files:
        with open(full, "rb") as fh:
            raw = fh.read()
        blob = api("POST", "/repos/%s/git/blobs" % REPO, {
            "content": base64.b64encode(raw).decode("ascii"),
            "encoding": "base64",
        }, tok)
        tree.append({"path": repo_path, "mode": "100644", "type": "blob", "sha": blob["sha"]})
        print("BLOB ok %-58s %6d B" % (repo_path, len(raw)))

    new_tree = api("POST", "/repos/%s/git/trees" % REPO, {"base_tree": base_sha, "tree": tree}, tok)
    print("TREE %s" % new_tree["sha"])

    msg = ("prj17: A-S3 PC2 relay (physical board A / logical G2) build skeleton\n\n"
           "- prj/project_17: 3x Aurora XCI (prj15) + DDR4 MIG (prj10, System_Clock No_Buffer)\n"
           "- MicroBlaze control BD (mb_ctrl) + relay17_ctrl_axil AXI-Lite register file\n"
           "- relay17_top: SFPA RX -> DDR4 frame slots -> G2 gate -> SFPB TX;\n"
           "  SFPC RX -> GE1 TX outlet; GE1 RX -> SFPC TX reverse ACK; SFPB RX -> SFPA TX\n"
           "- sim: behavioral AXI4 RAM model + directed TB (R2/R3/R4 core), 21/21 PASS\n"
           "- docs: DESIGN / PROGRESS with provenance and measured facts\n\n"
           "Baseline EIF 9dc12146; S0 S0-v2-rc1 (GSnFPipe e8c38b48).\n")
    commit = api("POST", "/repos/%s/git/commits" % REPO, {
        "message": msg, "tree": new_tree["sha"], "parents": [base_sha],
    }, tok)
    print("COMMIT %s" % commit["sha"])

    try:
        ref = api("POST", "/repos/%s/git/refs" % REPO, {
            "ref": "refs/heads/" + BRANCH, "sha": commit["sha"],
        }, tok)
        print("REF %s -> %s" % (ref.get("ref"), ref.get("object", {}).get("sha")))
    except urllib.error.HTTPError as e:
        print("REF_FAILED %s %s" % (e.code, e.read().decode("utf-8", "replace"))[:400])
        sys.exit(1)

    print("PUSH_OK branch=%s commit=%s files=%d" % (BRANCH, commit["sha"], len(files)))


if __name__ == "__main__":
    main()
