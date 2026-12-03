# -*- coding: utf-8 -*-
"""解决 make-injections.mjs 的 rebase 冲突：全部保留 v4 侧（我的提交），丢弃远端 v3 侧。"""
import re, io, sys, shutil, os
sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", errors="replace")

P = r"C:\Users\23725\Documents\deepseek-harness\default-workspace\dsh-attention-notifier\overlay\make-injections.mjs"
BAK = P + ".bak-conflict-20261020"
src = open(P, encoding="utf-8", errors="replace").read()
if not os.path.exists(BAK):
    shutil.copy2(P, BAK)
    print("备份:", BAK)

# 冲突块: <<<<<<< HEAD <v3 内容> ======= <v4 内容> >>>>>>> <hash/说明>
pat = re.compile(r"<<<<<<< HEAD\r?\n(?P<v3>.*?)\r?\n=======\r?\n(?P<v4>.*?)\r?\n>>>>>>> [^\r\n]*", re.DOTALL)

kept = []
def repl(m):
    v4 = m.group("v4")
    kept.append(v4[:60].replace("\n", " "))
    return v4

out, n = pat.subn(repl, src)
print(f"解决冲突块: {n} 处")
for k in kept:
    print("  保留 v4:", k)

# 清理可能残留的孤立标记
left = len(re.findall(r"<<<<<<<|>>>>>>>", out))
print("残留冲突标记:", left)
if left:
    print("!! 仍有残留，需人工检查")
    sys.exit(1)

open(P, "w", encoding="utf-8").write(out)
print("已写入（v4）")

chk = open(P, encoding="utf-8", errors="replace").read()
print("\n== 校验 ==")
for k in ["patch v4", "__dshAttnBlink", "BLINK_MS = 700", "FLASH_REARM_MS", "preload bridge v4 exposed"]:
    print(("OK  " if k in chk else "MISS"), k)
print("v3 残留:", "patch v3" in chk)
