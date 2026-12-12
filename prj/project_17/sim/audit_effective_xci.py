"""Check the effective Vivado XCIs after regenerating the four PR #29 inputs."""
import hashlib
import json
from pathlib import Path
from zipfile import ZipFile

import sys
root = Path(__file__).resolve().parents[1]
base = root / 'out/vivado/prj17.srcs/sources_1/ip'
parameters = ("component_parameters", "model_parameters", "project_parameters")
mig_prefix = "evidence/vivado/prj16.srcs/sources_1/ip"
diffs = {}


def unpack(data):
    return json.loads(data)["ip_inst"]


def values(ip, group):
    return {key: entries[0]["value"] for key, entries in ip["parameters"].get(group, {}).items()}


assert hashlib.file_digest(open(sys.argv[1],'rb'),'sha256').hexdigest()=='c0b135ef0cfaa3675197bc3f28ed70c7593381b79e65ccf793e199765ff1290c'
with ZipFile(sys.argv[1]) as kit:
    for name, a_name in (("aurora_64b66b_0", "aurora_64b66b_0"),
                         ("aurora_64b66b_1", "aurora_64b66b_0"),
                         ("aurora_64b66b_2", "aurora_64b66b_0"), ("ddr4_0", "ddr4_0")):
        source = kit.read(f"{mig_prefix}/{a_name}/{a_name}.xci")
        relay = (base / f"{name}/{name}.xci").read_bytes()
        a, b = unpack(source), unpack(relay)
        assert values(a, "runtime_parameters")["SWVERSION"] == values(b, "runtime_parameters")["SWVERSION"] == "2023.1"
        groups = {}
        for group in parameters:
            lhs, rhs = values(a, group), values(b, group)
            groups[group] = {k: [lhs.get(k), rhs.get(k)] for k in sorted(set(lhs) | set(rhs))
                             if lhs.get(k) != rhs.get(k)}
        if name.startswith("aurora"):
            actual=values(b,parameters[0])
            assert actual['C_START_LANE']==['X1Y11','X1Y9','X1Y10'][int(name[-1])]
            for key in ('C_AURORA_LANES','C_LINE_RATE','C_REFCLK_FREQUENCY','C_USE_BYTESWAP','interface_mode'):
                assert actual[key]==values(a,parameters[0])[key]
        if name == "ddr4_0":
            for key in ("System_Clock", "C0.DDR4_AxiDataWidth", "C0.DDR4_AxiAddressWidth",
                        "C0.DDR4_AxiIDWidth", "C0.DDR4_AxiNarrowBurst", "C0.DDR4_DataWidth"):
                assert values(a, parameters[0])[key] == values(b, parameters[0])[key]
        if name in ("aurora_64b66b_0", "ddr4_0"):
            assert a["boundary"] == b["boundary"]
        if name == "aurora_64b66b_0":
            assert not any(groups.values()), groups
        diffs[name] = {"prj16_sha256": hashlib.sha256(source).hexdigest(),
                       "prj17_regenerated_sha256": hashlib.sha256(relay).hexdigest(),
                       "boundary_matches": a["boundary"] == b["boundary"], "differences": groups}
print(json.dumps(diffs, indent=2))
