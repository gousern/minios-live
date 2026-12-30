# toolbox — 一键生成 MiniOS 定制版

不 merge 上游、不留脏 fork：**上游最新 code + 本目录 = 本仓库定制树**。

## 构成

| 路径 | 内容 | 数量 |
|---|---|---|
| `patches/` | 对上游已有文件的修改（相对上游 `6d514e76` / v6.0.5） | 5 组 / 18 文件 |
| `overlay/` | 上游没有的新文件（路径镜像，保留可执行位与 symlink） | 45 文件 |
| `customize.sh` | 应用脚本（幂等、预检拦截、退出码语义化） | — |

## 用法

```bash
# 拉上游最新
git clone https://github.com/minios-linux/minios-live.git /tmp/minios-upstream

# 生成定制版（幂等，可重复跑）
./toolbox/customize.sh /tmp/minios-upstream

# 预检（不改动任何文件）/ 漂移自检
./toolbox/customize.sh --check /tmp/minios-upstream
./toolbox/customize.sh --verify
```

退出码：`0` 成功 · `1` 冲突或漂移 · `2` 用法错误。

## 安全性质（均有测试覆盖）

- **预检先行**：任一 patch 冲突 → 零改动退出，绝不半应用
- **幂等**：重复执行 = no-op（patch 已应用则 skip，overlay 逐条比对）
- **--verify 漂移检测**：改了实际文件没同步定制层（或反之）→ 报错退出
- **symlink/权限保真**：overlay 用 `git archive` 导出，19 个可执行脚本 + 1 个 symlink 完整保留
- **非 git 目标**（tarball）自动回退 `patch -p1`

## 上游更新时

```bash
git clone https://github.com/minios-linux/minios-live.git /tmp/mu
./toolbox/customize.sh --check /tmp/mu   # 先看哪些 patch 冲突
./toolbox/customize.sh /tmp/mu           # 无冲突 → 直接生成
# 冲突 → 手工解完后，用新上游重新生成 patches：
#   git diff --diff-filter=M <新上游> HEAD -- <冲突文件> > toolbox/patches/NN-xxx.patch
```

维护铁律：**改定制 = 改仓库实际文件 → 跑 `--verify` 确认定制层同步 → 一起提交**。

## 笔记本环境持续一致（laptop-sync）

两方恒等链：**笔记本 ↔ ISO rootcopy**（同步是单向拷贝，任何单边改动都会被 cmp 抓到）。

```bash
./toolbox/laptop-sync.sh --check   # 两方对比 + XKB 推导，drift → exit 1（提交前跑）
./toolbox/laptop-sync.sh --sync    # 笔记本 → ISO 单向拷贝（环境改了之后跑）
```

覆盖：XFCE 快捷键 xml、xfwm4（theme/字体/按钮）、终端 accels、set-resolution.sh；
XKB 无 ISO 文件对应，由脚本推导比对（setxkbmap query ↔ build.conf + keyboard-layout.xml）。
