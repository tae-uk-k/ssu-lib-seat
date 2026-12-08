"""Build the standalone Korean QA explorer from recorded runs. No network."""
import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parent

def read(name):
    return json.loads((root / name).read_text(encoding="utf-8-sig"))

def index(rows):
    return {r["id"]: r for r in rows}

graph = read("independent/graph.json")
# Preserve the independent audit snapshot and include the later home shortcuts.
graph["nodes"].append(dict(id="quick", label="빈자리 바로 예약", group="예약"))
graph["edges"].extend([
    dict(source="map", target="quick", label="홈 또는 확대 도면에서 빈자리 두 번 누르기"),
    dict(source="list", target="quick", label="빈 번호 두 번 누르기"),
    dict(source="map", target="start", label="사용 중인 자리 두 번 누르기 · 선택 순서대로 시작"),
    dict(source="list", target="start", label="사용 중인 번호 두 번 누르기 · 선택이 없으면 해당 자리만 대기"),
    dict(source="quick", target="ask", label="기존 배정 교체 동의"),
    dict(source="quick", target="assigned", label="같은 빈자리 배정 성공"),
    dict(source="quick", target="stop", label="선점·거절 시 대기 없이 종료"),
    dict(source="home", target="mine", label="상단 내 자리 바로가기"),
    dict(source="home", target="config", label="상단 유지 설정·관리 바로가기"),
])
for edge in graph["edges"]:
    if (edge["source"], edge["target"]) == ("map", "pick"):
        edge["label"] = "선택 순서 지정·개별 해제·모두 해제"
(root / "graph.json").write_text(json.dumps(graph, ensure_ascii=False, indent=2), encoding="utf8")
latest = max((root / "matrix").glob("run-*.json"), key=lambda p:int(p.stem.split("-")[1]))
rows = read(latest)["rows"]
early = index(read("matrix/run-1796715960379915.json")["rows"])
middle = index(read("matrix/run-1796715991590959.json")["rows"])
for r in rows:
    # Only compare identical inputs with the same oracle. The original joint
    # simulation had a clock mismatch. Do not count it as a product defect.
    old = (middle if r["suite"] == "deadline" else early).get(r["id"])
    if r["suite"] in ("swap","deadline","recovery") and old and old["input"]==r["input"] and old.get("expected")==r.get("expected"):
        if old["status"]=="fail":
            r.update(before=old["actual"],priorTrace=old.get("trace",[]))
life = index(read("life/first.json"))
for r in read("life/final.json"):
    old=life[r["id"]]
    assert old["input"]==r["input"] and old["expected"]==r["expected"]
    if old["status"]=="fail":
        r.update(before=old["actual"],priorTrace=old["trace"])
    rows.append(r)
swap=index(read("swap/before.json"))
for raw in read("swap/final.json"):
    old=swap[raw["id"]]
    dims={k:raw[k] for k in ("confirmed","consent","stopDuringRelease","release","target","restore")}
    assert all(old[k]==v for k,v in dims.items()) and old["expected"]==raw["expected"]
    row=dict(id=raw["id"],suite="transfer",input=dims,expected=raw["expected"],actual=raw["actual"],status="pass" if raw["pass"] else "fail")
    if not old["pass"]: row["before"]=old["actual"]
    rows.append(row)
assert len(index(rows))==len(rows)
assert all(r["status"] in ("pass","fail","impossible","unexecuted") for r in rows)
data=dict(graph=graph,rows=rows,source_sha256=hashlib.sha256(latest.read_bytes()).hexdigest())
payload=json.dumps(data,ensure_ascii=False,separators=(',',':')).replace('<',r'\u003c')
out=root/'QA.html'
out.write_text((root/'viewer.template').read_text(encoding='utf8').replace('__DATA__',payload),encoding='utf8')
from collections import Counter
for suite in dict.fromkeys(r['suite'] for r in rows):
    sub=[r for r in rows if r['suite']==suite]
    print(suite,Counter(r['status'] for r in sub),sum('before' in r for r in sub))
print(out)
