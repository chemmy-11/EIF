import json, pathlib
base = pathlib.Path(r"D:\FPGA\prj\project_17\out\as12_20261213\sources\prj\project_17\ip")
def load(name):
    doc = json.loads((base/name/f"{name}.xci").read_text(encoding="utf-8"))
    pars = doc.get("ip_inst", {}).get("parameters", {})
    out = {}
    for section, body in pars.items():
        if not isinstance(body, dict):
            continue
        for k, v in body.items():
            if isinstance(v, list) and v and isinstance(v[0], dict):
                out.setdefault(k.upper(), v[0].get("value"))
    return out
A, C = load("aurora_64b66b_0"), load("aurora_64b66b_2")
FIELDS = ["CHANNEL_ENABLE","C_AURORA_LANES","C_LANE_WIDTH","C_LINE_RATE","C_REFCLK_FREQUENCY",
          "INTERFACE_MODE","FLOW_MODE","DATAFLOW_CONFIG","C_USER_INTERFACE","CRC_MODE",
          "C_USE_BYTESWAP","C_NFC","C_UFC","C_STREAM","C_GT_TYPE","C_REMWIDHT"]
print(f"{'PARAM':<24}{'A-link(X1Y11)':<16}{'C-link(X1Y10)':<16}same?")
print("-"*74)
all_same = True
for f in FIELDS:
    a, c = A.get(f), C.get(f)
    if a is None and c is None:
        continue
    same = a == c
    all_same &= same
    print(f"{f:<24}{str(a):<16}{str(c):<16}{'OK' if same else 'DIFF'}")
print("-"*74)
print(f"DATA_PATH_AND_FRAMING_IDENTICAL = {all_same}")
print(f"total_params_compared = {len([f for f in FIELDS if A.get(f) is not None or C.get(f) is not None])}")
diff = [k for k in set(A) | set(C) if A.get(k) != C.get(k)]
print(f"params_differing_overall = {len(diff)}")
for k in sorted(diff)[:12]:
    print(f"  {k}: A={A.get(k)}  C={C.get(k)}")
