#!/usr/bin/env python3
"""Xcode Cloud（苹果的云端编译）的命令行：建工作流、在分支上打 TestFlight 包、看构建。

用 App Store Connect API 钥匙（本机 ~/.config/appstoreconnect/ 的 issuer-id、key-id、api-key.p8，
或环境变量 ASC_KEY_DIR 指过去）。要 PyJWT 和 cryptography。做法见 docs/XCODE_CLOUD.md。

  scripts/xcode-cloud.py status            产品、工作流、最近的构建
  scripts/xcode-cloud.py setup [--dry-run] 建（或改）两个工作流：发版、分支试用
  scripts/xcode-cloud.py build <分支>      在分支上打一个只给内部测试的 TestFlight 包
  scripts/xcode-cloud.py run <构建 ID>     看一次构建每个动作的结果和问题
"""
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt

API = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = "io.awe0.beam"
REPO = "awe0io/Beam"

# 两个工作流（名字就是认它们的依据，别在网页上改名）。
RELEASE = "发版"
BRANCH = "分支试用"

# 和 apple.yml 在 GitHub 的 macos-26 上实际用的 Xcode 同一版（它的 Show toolchain 一步打印）。
# GitHub 那边升级了就改这里，再跑一次 setup。
XCODE = os.environ.get("BEAM_XCODE", "Xcode 26.6")


def token():
    d = os.path.expanduser(os.environ.get("ASC_KEY_DIR", "~/.config/appstoreconnect"))
    read = lambda name: open(os.path.join(d, name)).read().strip()
    now = int(time.time())
    return jwt.encode(
        {"iss": read("issuer-id"), "iat": now, "exp": now + 1200, "aud": "appstoreconnect-v1"},
        open(os.path.join(d, "api-key.p8")).read(),
        algorithm="ES256",
        headers={"kid": read("key-id"), "typ": "JWT"},
    )


_TOKEN = None


def call(method, path, body=None, params=None):
    global _TOKEN
    _TOKEN = _TOKEN or token()
    url = API + path + ("?" + urllib.parse.urlencode(params) if params else "")
    req = urllib.request.Request(
        url,
        method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": "Bearer " + _TOKEN, "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req) as resp:
            raw = resp.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        detail = e.read().decode(errors="replace")
        try:
            errors = json.loads(detail).get("errors", [])
            detail = "\n".join(f"  {x.get('title')}: {x.get('detail')}" for x in errors) or detail
        except ValueError:
            pass
        sys.exit(f"{method} {path} 失败（HTTP {e.code}）：\n{detail}")


def all_pages(path, params=None):
    out, page = [], call("GET", path, params=params)
    while True:
        out += page.get("data", [])
        nxt = page.get("links", {}).get("next")
        if not nxt:
            return out
        page = call("GET", nxt.removeprefix(API))


def product():
    for p in all_pages("/v1/ciProducts", {"include": "app", "limit": 200}):
        app = p["relationships"].get("app", {}).get("data")
        if app:
            info = call("GET", f"/v1/apps/{app['id']}", params={"fields[apps]": "bundleId"})
            if info["data"]["attributes"]["bundleId"] == BUNDLE_ID:
                return p
    sys.exit("Xcode Cloud 里还没有 Beam：先在 App Store Connect → Beam → Xcode Cloud 开通并授权 GitHub 仓库（docs/XCODE_CLOUD.md）。")


def repository(prod):
    repos = all_pages(f"/v1/ciProducts/{prod['id']}/primaryRepositories")
    for r in repos:
        a = r["attributes"]
        if a.get("ownerName", "").lower() + "/" + a.get("repositoryName", "").lower() == REPO.lower():
            return r
    sys.exit(f"Xcode Cloud 的 Beam 没连上仓库 {REPO}")


def workflows(prod):
    return {w["attributes"]["name"]: w for w in all_pages(f"/v1/ciProducts/{prod['id']}/workflows")}


def xcode_and_macos():
    """钉在 XCODE 这一版（和 GitHub 上编译测试用的同一版，免得两边编译器不一样），macOS 用它配套的最新一版。"""
    data = call("GET", "/v1/ciXcodeVersions", params={"include": "macOsVersions", "limit": 50})
    pick = next((x for x in data["data"] if x["attributes"]["name"] == XCODE), None)
    if not pick:
        sys.exit(f"Xcode Cloud 上没有 {XCODE}；可选：" + "、".join(x["attributes"]["name"] for x in data["data"]))
    names = {m["id"]: m["attributes"]["name"] for m in data.get("included", [])}
    macs = [m["id"] for m in pick["relationships"]["macOsVersions"]["data"]]
    mac = next((m for m in macs if not names.get(m, "").startswith("Latest")), macs[0])
    print(f"Xcode：{XCODE}（{pick['attributes']['version']}）；macOS：{names.get(mac, mac)}")
    return pick["id"], mac


def archive(audience):
    return {
        "name": "Archive - iOS",
        "actionType": "ARCHIVE",
        "destination": "ANY_IOS_DEVICE",
        "buildDistributionAudience": audience,
        "platform": "IOS",
        "scheme": "Beam",
        "isRequiredToPass": True,
    }


def specs():
    # 发版：apple.yml 发完 GitHub Release 打标签 vX.Y.Z，这里看到新标签就签名、传 TestFlight（能提交审核）。
    release = {
        "name": RELEASE,
        "description": "GitHub 发版打的标签 vX.Y.Z 触发：签名、传 TestFlight。版本号取标签（ci_scripts/ci_post_clone.sh）。",
        "tagStartCondition": {
            "source": {"isAllMatch": False, "patterns": [{"pattern": "v", "isPrefix": True}]},
            "filesAndFoldersRule": {"mode": "START_IF_ANY_FILE_MATCHES", "matchers": []},
            "autoCancel": False,
        },
        "actions": [archive("APP_STORE_ELIGIBLE")],
    }
    # 分支试用：只手动开（scripts/xcode-cloud.py build <分支>），只给内部测试，不能提交审核。
    branch = {
        "name": BRANCH,
        "description": "PR 分支上给用户先试：scripts/xcode-cloud.py build <分支>。只给内部测试。",
        "manualBranchStartCondition": {"source": {"isAllMatch": True, "patterns": []}},
        "actions": [archive("INTERNAL_ONLY")],
    }
    for s in (release, branch):
        s.update({"isEnabled": True, "isLockedForEditing": False, "clean": False,
                  "containerFilePath": "Beam.xcodeproj"})
    return [release, branch]


def setup(dry_run):
    prod = product()
    repo = repository(prod)
    xcode, mac = xcode_and_macos()
    existing = workflows(prod)
    for spec in specs():
        rel = {
            "xcodeVersion": {"data": {"type": "ciXcodeVersions", "id": xcode}},
            "macOsVersion": {"data": {"type": "ciMacOsVersions", "id": mac}},
        }
        old = existing.get(spec["name"])
        if old:
            body = {"data": {"type": "ciWorkflows", "id": old["id"], "attributes": spec, "relationships": rel}}
            method, path, verb = "PATCH", f"/v1/ciWorkflows/{old['id']}", "改"
        else:
            rel["product"] = {"data": {"type": "ciProducts", "id": prod["id"]}}
            rel["repository"] = {"data": {"type": "scmRepositories", "id": repo["id"]}}
            body = {"data": {"type": "ciWorkflows", "attributes": spec, "relationships": rel}}
            method, path, verb = "POST", "/v1/ciWorkflows", "建"
        if dry_run:
            print(f"{verb}工作流 {spec['name']}：", json.dumps(body, ensure_ascii=False, indent=1))
            continue
        call(method, path, body)
        print(f"{verb}好了：{spec['name']}")
    others = sorted(set(existing) - {RELEASE, BRANCH})
    if others:
        print("另外还有这些工作流（开通时自动建的默认工作流可以在网页上删掉）：", "、".join(others))


def build(branch):
    prod = product()
    repo = repository(prod)
    wf = workflows(prod).get(BRANCH) or sys.exit(f"没有工作流“{BRANCH}”，先跑 setup")
    ref = next(
        (r for r in all_pages(f"/v1/scmRepositories/{repo['id']}/gitReferences", {"limit": 200})
         if r["attributes"]["kind"] == "BRANCH" and r["attributes"]["name"] == branch and not r["attributes"].get("isDeleted")),
        None,
    ) or sys.exit(f"Xcode Cloud 还没看到分支 {branch}（刚推的等一两分钟再试）")
    run = call("POST", "/v1/ciBuildRuns", {"data": {
        "type": "ciBuildRuns",
        "attributes": {"clean": False},
        "relationships": {
            "workflow": {"data": {"type": "ciWorkflows", "id": wf["id"]}},
            "sourceBranchOrTag": {"data": {"type": "scmGitReferences", "id": ref["id"]}},
        },
    }})["data"]
    print(f"开始了：构建 {run['attributes'].get('number')}（ID {run['id']}），分支 {branch}")
    print(f"看进度：scripts/xcode-cloud.py run {run['id']}")


def status():
    prod = product()
    print(f"产品：{prod['attributes'].get('name')}（{prod['id']}）")
    for name, w in workflows(prod).items():
        a = w["attributes"]
        print(f"- 工作流 {name}（{w['id']}）{'' if a.get('isEnabled') else '（停用）'}")
    runs = call("GET", f"/v1/ciProducts/{prod['id']}/buildRuns",
                params={"limit": 10, "sort": "-number", "include": "workflow,sourceBranchOrTag"})
    names = {i["id"]: i["attributes"].get("name") for i in runs.get("included", [])}
    print("最近的构建：")
    for r in runs["data"]:
        a, rel = r["attributes"], r["relationships"]
        wf = names.get((rel.get("workflow", {}).get("data") or {}).get("id"), "?")
        ref = names.get((rel.get("sourceBranchOrTag", {}).get("data") or {}).get("id"), "?")
        print(f"  {a.get('number')}  {wf:6}  {ref:28}  {a.get('executionProgress')}  {a.get('completionStatus') or ''}"
              f"  {a.get('createdDate', '')[:16]}  ID {r['id']}")


def show_run(run_id):
    r = call("GET", f"/v1/ciBuildRuns/{run_id}")["data"]["attributes"]
    print(f"构建 {r.get('number')}：{r.get('executionProgress')} {r.get('completionStatus') or ''}")
    for act in all_pages(f"/v1/ciBuildRuns/{run_id}/actions"):
        a = act["attributes"]
        counts = a.get("issueCounts") or {}
        print(f"- {a.get('name')}：{a.get('executionProgress')} {a.get('completionStatus') or ''}"
              f"  错误 {counts.get('errors', 0)}，警告 {counts.get('warnings', 0)}")
        for issue in all_pages(f"/v1/ciBuildActions/{act['id']}/issues"):
            i = issue["attributes"]
            if i.get("issueType") in ("ERROR", "TEST_FAILURE"):
                loc = i.get("fileSource") or {}
                print(f"    {i.get('issueType')}: {i.get('message')}  {loc.get('path', '')}:{loc.get('lineNumber', '')}")


def main(argv):
    if len(argv) < 2 or argv[1] in ("-h", "--help"):
        print(__doc__)
        return
    cmd = argv[1]
    if cmd == "status":
        status()
    elif cmd == "setup":
        setup("--dry-run" in argv)
    elif cmd == "build" and len(argv) == 3:
        build(argv[2])
    elif cmd == "run" and len(argv) == 3:
        show_run(argv[2])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
