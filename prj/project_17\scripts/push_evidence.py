#!/usr/bin/env python3
"""把 docs/evidence/ 下的证据日志追加到 prj17 分支（新提交，父=branch 当前 commit）。

不改 master、不删文件；只更新 refs/heads/prj17-as3-pc2-20261212（快进）。
"""
import base64
import json
import os
import sys
import urllib.error
import urllib.request

REPO = "ljh888666/EIF"
BRANCH = "prj17-as3-pc2-20261212"
TOKEN_FILE = r"C:\Users\ljh\.dsh\secrets\github_token"
SRC_DIR = r"D:\fpga\as3\eif\prj\project_17\docs\evidence"
REPO_PREFIX = "prj/project_17/docs/evidence"


def token():
    with open(TOKEN_FILE, "r", encoding="utf-8") as f:
        return f.read().strip()


def api(method, path, payload=None, tok=None):
    url = "https://api.github.com" + path
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", "Bearer " + tok)
    req.add_header("Accept", "application/vnd.github+json")
    req.add_header("X-GitHub-Api-Version", "2022-11-28")
    if data:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            body = resp.read().decode("utf-8")
            return json.loads(body) if body.strip() else {}
    except urllib.error.HTTPError as e:
        print("HTTP %s %s" % (e.code, e.read().decode("utf-8", "replace")[:300]))
        raise


def main():
    tok = token()
    ref = api("GET", "/repos/%s/git/ref/heads/%s" % (REPO, BRANCH), None, tok)
    parent = ref["object"]["sha"]
    print("PARENT %s" % parent)

    tree = []
    for name in sorted(os.listdir(SRC_DIR)):
        p = os.path.join(SRC_DIR, name)
        if not os.path.isfile(p):
            continue
        raw = open(p, "rb").read()
        blob = api("POST", "/repos/%s/git/blobs" % REPO, {
            "content": base64.b64encode(raw).decode("ascii"),
            "encoding": "base64"}, tok)
        tree.append({"path": "%s/%s" % (REPO_PREFIX, name), "mode": "100644",
                     "type": "blob", "sha": blob["sha"]})
        print("BLOB %-34s %6d B" % (name, len(raw)))

    new_tree = api("POST", "/repos/%s/git/trees" % REPO,
                   {"base_tree": parent, "tree": tree}, tok)
    # base_tree 需要用父提交的 tree；这里用 commit 的 tree sha
    commit_obj = api("GET", "/repos/%s/git/commits/%s" % (REPO, parent), None, tok)
    new_tree = api("POST", "/repos/%s/git/trees" % REPO,
                   {"base_tree": commit_obj["tree"]["sha"], "tree": tree}, tok)
    print("TREE %s" % new_tree["sha"])

    msg = ("prj17: add R1-R5 evidence logs under docs/evidence\n\n"
           "- r2_mig_example_sim.log: MIG example design (PHY+controller+DDR4 device model) TEST PASSED\n"
           "- r2_mig_axi_probe.log: our write/read engines vs the real MIG AXI (WBEAT0/ARBEAT0 probes)\n"
           "- r2r3r4_tb_relay17_xsim.log: 21/21 directed checks on the behavioral AXI slave\n")
    commit = api("POST", "/repos/%s/git/commits" % REPO, {
        "message": msg, "tree": new_tree["sha"], "parents": [parent]}, tok)
    print("COMMIT %s" % commit["sha"])

    api("PATCH", "/repos/%s/git/refs/heads/%s" % (REPO, BRANCH),
        {"sha": commit["sha"], "force": True}, tok)
    print("PUSH_OK %s %s" % (BRANCH, commit["sha"]))


if __name__ == "__main__":
    main()
