---
name: php85-sidecar
description: 在跑着 CentOS 7 老容器（Apache httpd + Remi php74 的 php-fpm 池）的服务器旁边部署 PHP 8.5 的 php-fpm sidecar 容器，并把站点一台服务器、一个站点地切到 PHP 8.5：只读预检、部署、lint 对比、建池、vhost 测试、切换、验证、一步回滚。用户说 升级 PHP / 上 PHP 8 / PHP 8.5 / CentOS 7 老容器升不了 PHP / 把某个站点切到 8.5 / 切回 php74 / 回滚 / 升级 sidecar 镜像 / 在 8.5 上跑 composer / 先演练一遍 时使用。Deploy a PHP 8.5 php-fpm sidecar next to a CentOS 7 container that runs Remi php74 pools, and switch sites to it one server and one site at a time, with rollback.
---

# php85-sidecar

你在帮用户操作服务器。目标是让站点改用 PHP 8.5，同时线上不出事、随时退得回去。原理和设计在仓库的
`README.md`，开始前读一遍「适用环境」「设计」「与 php74 的差异」。

用户可能是把 README「快速开始」里的一段提示词贴给你的。提示词只说了仓库在哪、要做哪件事；怎么做以本文为准：
部署并切站点走「流程」的 1 到 4，回滚走第 5 节，升级镜像走第 6 节，演练走最后一节。提示词里说「由我来选」的
地方，一定先把选项列给用户，等用户选。

## 规则

1. **先只读，后改动。** 预检、lint、状态查询可以直接做。下面标了「改动」的步骤，先告诉用户：要改什么、影响哪些
   站点和服务器、怎么撤销（每一步的撤销命令都写在下面），得到明确同意后再执行。一次同意只管一步。
2. **一次一台服务器、一个站点。** 先切已经从负载均衡摘掉流量的那一台，验证通过再放流量，然后才是下一台。
3. **看结尾。** 每个脚本最后一行是 `RESULT: OK`、`RESULT: WARN` 或 `RESULT: FAILED`。`FAILED` 就停下，把原因原样
   告诉用户，不要改脚本、不要跳过检查、不要手工硬做。`WARN` 要逐条向用户说明。
4. **不要碰的东西：** 老容器里 php74 的 php-fpm（重载它会打断所有站点正在处理的请求）、老容器本身、别的站点的
   vhost。httpd 只做平滑重载，由脚本在 `httpd -t` 通过之后做。
5. **保密。** 不打印 `.env`、数据库密码、密钥。用户的域名、IP、路径只用于当前操作，不写进本仓库的文件、提交、
   issue。
6. **共用存储。** 多台服务器挂同一个 NAS 时，池文件和 vhost 改一次、所有服务器都看得到。所以 vhost 换上之前，
   每台都要先测试。

**演练环境例外：** 在 `tests/playground.sh` 起的演练环境里（老容器叫 `php85-playground-old`），没有真实站点，规则 1
的逐步同意可以省掉：开始前向用户确认一次「这是演练环境，我连续做完」即可；用户自己已经说了这是演练、让你连续做，
就算确认过了，不用再问。下面「开始之前问清楚」的问题在演练里也不用问（站点是 `test.local`，只有这一台）。取镜像和
`tests/playground.sh up` / `down` 也在这个例外里。其余规则照旧，尤其是规则 3。用户没说这是演练、你做到一半才看出来
（老容器叫 `php85-playground-old`，站点是 `test.local`）时，把看到的告诉用户，仍然照用户给你的要求一步一步问，不要
自己套用这个例外。

## 开始之前问清楚

- 在哪台服务器上做。你是直接在服务器上，还是通过 SSH。需要 root 或能用 docker 的账号。
- 有几台服务器、是否共用存储、流量怎么摘（负载均衡的权重，或者 hosts）。
- 要切哪个站点。站点名取它 php74 池的名字：池是 `[www.example.com-php74]`，站点名就是 `www.example.com`。
- 站点的代码目录（`/var/www` 下的哪个目录）。

把本仓库放在服务器的 `/root/php85-sidecar`，以下命令都在这个目录里执行。通过 SSH 操作时，每条命令都要在服务器上
执行，不是在你本机。

服务器上还没有本仓库时，从 Gitee 镜像取（国内的服务器连 GitHub 常常很慢或连不上；两边内容相同）：

```bash
git clone https://gitee.com/yunbiyun/php85-sidecar-release.git /root/php85-sidecar
# 没有 git 时（国内的服务器常常没装）：
mkdir -p /root/php85-sidecar && curl -fsSL https://gitee.com/yunbiyun/php85-sidecar-release/repository/archive/main.tar.gz \
    | tar -xz --strip-components=1 -C /root/php85-sidecar
ls /root/php85-sidecar/scripts/deploy.sh      # 看得到这个文件才算取到了；curl 或 tar 报错就是没取到
```

Gitee 连不上或超时（比如服务器在境外）才换 GitHub：`git clone https://github.com/huangsen365/php85-sidecar-release.git
/root/php85-sidecar`，没有 git 时把上面 curl 的地址换成
`https://github.com/huangsen365/php85-sidecar-release/archive/refs/heads/main.tar.gz`。

用户想先演练、或者你对环境没有把握时，建议先在一台测试机上演练，见本文最后一节。

## 流程

### 1. 预检（只读）

```bash
scripts/preflight.sh
```

- `FAILED`：这台服务器不在支持范围内。把 `FAIL` 行告诉用户，到此为止。
- `WARN`：逐条解释。常见的有：session 目录不在卷上（切换时已登录用户会掉线）、php74 的池文件在容器里（脚本会
  通过 docker exec 读）、vhost 在容器里（`vhost-*.sh` 用不了，只能按 README 手工做，先和用户确认）。
- 记下它列出的可迁站点（`74NN:<站点>`）和不能迁的池。用户要切的站点不在可迁列表里，就不能用这套工具切。
- 有多个老容器时把名字作为参数：`scripts/preflight.sh <容器名>`。

### 2. 镜像（不算改动，告诉用户一声就可以做：只往本目录的 `dist/` 和 docker 的镜像里写，下载约 200 MB）

```bash
scripts/fetch-image.sh            # 本仓库这一版的镜像；要别的版本，把标签作为参数：scripts/fetch-image.sh <标签>
```

- **不要自己先 `docker pull`。** 国内的服务器多半连不上 ghcr.io，只会白等。脚本按这个顺序找，哪条通用哪条：`dist/`
  里已有的离线包 → Gitee 镜像的离线包（国内最快；在那里分成几段，脚本自己合并）→ GitHub Release 的离线包 →
  `docker pull`。下载的包和发行版的 sha256 一致才加载。
- 下载要几分钟（约 200 MB，中间没有进度输出）：执行这条命令时把你自己的命令超时放到 15 分钟以上。还是被你的工具
  中断了，就原样再执行一次，它会重新来过；镜像已经加载好的话它会直接认出来。
- 输出里某一条路超时或报错是正常的，脚本会自己换下一条：不要重试，不要处理，只看结尾的 `RESULT`。向用户汇报时说明
  最后用的是哪条路（`…is on this host, from Gitee` / `from GitHub` 那一行）。
- `RESULT: OK`：它会说镜像是从哪条路来的，并在 `next:` 一行给出下一步要用的完整镜像名
  `ghcr.io/huangsen365/php85-sidecar:<标签>`。这只是镜像的名字，离线包加载出来的也叫这个，后面统一用它（离线包
  还会多加载出一个不带前缀的 `php85-sidecar:<标签>`，是同一个镜像，不用它）。`next:` 那行说的是真实部署的下一步；
  演练时下一步是 `tests/playground.sh up`；这台已经部署过另一个版本时，它说的是升级（第 6 节 d）。
- `RESULT: FAILED`：这台服务器哪条路都不通，多半是不能访问外网。不要跳过校验，不要用别处来的镜像。改成在一台能上网
  的机器上下载再传过去（你通过 SSH 操作时，你所在的机器通常就可以）：

  ```bash
  scripts/fetch-image.sh --download <标签>      # 在能上网的机器上、本仓库目录里；只下载和校验，不需要 docker
  scp dist/php85-sidecar_<标签>.tar.gz* <服务器>:/root/php85-sidecar/dist/
  scripts/fetch-image.sh <标签>                 # 在服务器上；它会用 dist/ 里的文件
  ```

  你也下载不了时，请用户从 Release 页面手工下载这一版的全部附件传到服务器的 `dist/`，再执行脚本：
  <https://gitee.com/yunbiyun/php85-sidecar-release/releases>（各个 `.part-NN` 分段和 `.sha256` 都要），或
  <https://github.com/huangsen365/php85-sidecar-release/releases>。
- 标签：不带参数时取 `.env.example` 里 `IMAGE` 的标签，也就是本仓库这一版。用户要最新版时，先 `git pull` 更新本仓库
  再执行；仓库不是 git 克隆来的，就在上面的 Release 页面上看最新的标签。
- 多台服务器：每台都要有镜像。第一台下载后离线包留在 `dist/` 里，拷到下一台的 `dist/` 可以省一次下载。

### 3. 部署 sidecar（改动：这台多一个容器，不影响任何站点）

```bash
scripts/deploy.sh ghcr.io/huangsen365/php85-sidecar:<标签>
```

- 第一次部署（还没有 `.env`）时它先再跑一遍预检、写 `.env`；然后建目录、启动容器、跑冒烟测试、检查老容器连得到
  sidecar。必须以 `RESULT: OK` 结束。
- 已经有 `.env` 时它原样使用，不会覆盖。提示「using the existing」时，先确认这个 `.env` 是这台机器的
  （`OLD_CONTAINER` 是这台的老容器），不是从别处拷来的或演练留下的。只看这一行，不要把整个 `.env` 打印出来：
  `grep '^OLD_CONTAINER=' .env`。
- 撤销：`docker compose down`（前提是这台还没有站点切到 8.5）。
- 多台服务器：每台都要部署，才能在那台上切站点。

### 4. 切一个站点

| 步骤 | 命令 | 在哪做 | 性质 | 撤销 |
|---|---|---|---|---|
| a | `scripts/lint-compare.sh <代码目录>` | 一台 | 只读 | 不需要 |
| b | `scripts/pool-add.sh <站点>` | 每台有 sidecar 的 | 改动：新增池文件、sidecar 平滑重载；站点仍在 php74 | `scripts/pool-remove.sh <站点>` |
| c | `scripts/vhost-stage.sh <站点>` | 每台 | 不动线上：只在本目录写 `staging/`、`backup/` | 不需要 |
| d | `scripts/vhost-test.sh <站点>` | 每台 | 不动线上：只在老容器的 `/tmp` 放临时副本，结束时删掉 | 不需要 |
| e | `scripts/vhost-apply.sh <站点>` | 共用存储做一次，否则每台 | 改动：vhost 多一行 include，不重载 httpd，行为不变 | `scripts/vhost-restore.sh <站点>` |
| f | `scripts/site-switch.sh on <站点>` | 要切的那一台 | 改动：这个站点在这台上改走 8.5 | `scripts/site-switch.sh off <站点>` |
| g | `scripts/site-status.sh <站点>` | 切了的那台 | 只读 | 不需要 |

c 和 d 不需要用户同意，可以连着做。

要点：

- **a.** 把 `NEW-8.5` 的文件列给用户：这些在 8.5 下编译不过，访问到就是 500。数量不为 0 时，建议先让开发修，
  是否继续由用户决定。lint 只查得出语法问题，告诉用户运行时问题要靠测试。目录里有不该扫的路径时用
  `EXCLUDE='./runtime/* ./vendor/*'`。
- **b.** 报「the site may call …, which the sidecar disables」时，这个站点不能原样迁（它需要的函数在 8.5 这边
  被统一禁用），停下来告诉用户。stderr 里的 `note: callable on 8.5, disabled on 7.4` 也要转告：这些函数在 8.5
  上会变成可用。
- **c.** 把打印出来的差异给用户看：应该只多一行 `IncludeOptional conf.d/php85-<站点>*.inc`，在 PHP 那一行之前、
  `gitpull.php` 那一行之后。
- **d.** 四条都是 `OK` 才能做 e。共用存储时每台服务器都要通过。
- **e.** 做完后没有任何站点改变。脚本在 `httpd -t` 失败时会自动换回原 vhost。
- **f.** 做之前确认：这台已经摘掉流量，或者用户明确同意直接切。做完立刻做 g，并让用户测试业务。
- **g.** 验证三件事：
  1. 页面正常：`curl -sk -o /dev/null -w '%{http_code}\n' --resolve <站点>:443:<这台的 IP> https://<站点>/`，再让用户测业务。
  2. 请求确实到了 8.5：先记下 `accepted conn`，发几个业务请求，再查一次。脚本自己每查一次也会让这个数加 1，
     所以要涨得比你查的次数多才算数。
  3. 错误日志没有新的报错。

验证通过、用户确认后，把这台的流量放回去，再到下一台从 b 开始（共用存储时 e 不用重复，脚本会说
「already has the include line」）。

### 5. 回滚（改动：这个站点在这台上回到 php74）

```bash
scripts/site-status.sh                  # 只读：这台上哪些站点在 8.5。用户没说切回哪个站点时，列给用户选
scripts/site-switch.sh off <站点>       # 改动：删掉这台的 .inc，平滑重载 httpd
scripts/site-status.sh <站点>           # 只读：第一行应该是 is on php74 on this host
```

出现用户不能接受的问题时，先回滚、再排查。`site-switch.sh off` 这一条就够了：池文件和 vhost 里那一行留着不起作用。
多台服务器时，每台切过的都要做一遍。服务器上的仓库比较旧、`scripts/site-status.sh` 不带站点名会报用法错误时，
站点名让用户告诉你，不要为了回滚先去更新仓库。

用户要求连准备工作也撤掉时，按这个顺序，每条都是改动：所有服务器上先 `site-switch.sh off`，再
`scripts/vhost-restore.sh <站点>`，最后 `scripts/pool-remove.sh <站点>`。站点还切着的服务器上后两个脚本会拒绝执行。

### 6. 升级镜像（改动：这台上已经切到 8.5 的站点会中断几秒）

a 到 c 不影响正在运行的容器和站点，可以直接做（做之前告诉用户一声）；d 是改动。「开始之前问清楚」里这一节只用得上
前两条（哪台服务器、有几台和流量怎么摘），站点和代码目录不用问。

**a. 更新本仓库。** 新版本的标签和脚本都在仓库里，所以先更新仓库。不要删目录：`.env`、`dist/`、`staging/`、
`backup/` 都在里面，更新不会动它们。

仓库是 git 克隆的（`ls -d .git` 有结果）：`git pull`。不是的话，重新下载源码包，覆盖仓库自己的文件（两种办法只做
一种）：

```bash
cd /root/php85-sidecar
curl -fsSL -o /tmp/php85-sidecar-src.tar.gz \
    https://gitee.com/yunbiyun/php85-sidecar-release/repository/archive/main.tar.gz \
  && tar -tzf /tmp/php85-sidecar-src.tar.gz > /dev/null \
  && tar -xzf /tmp/php85-sidecar-src.tar.gz --strip-components=1 -C /root/php85-sidecar \
  && echo "repository updated: $(grep '^IMAGE=' .env.example)"
```

- 最后一行是 `repository updated: IMAGE=…` 才算更新成功。先下载成文件、检查过再解开，下载断了不会留下半新半旧的
  仓库；没有这一行就停下，把报错告诉用户。
- Gitee 取不到时把地址换成 `https://github.com/huangsen365/php85-sidecar-release/archive/main.tar.gz`。记下是从哪边
  更新的：Gitee 镜像在 GitHub 发布之后才同步，可能晚一些。
- 覆盖不会删掉新版本里已经去掉的文件，留着不影响使用。

**b. 看现状（只读），告诉用户。**

```bash
scripts/site-status.sh                  # 第一行：sidecar 现在运行的镜像。后面：哪些站点在 8.5 上（升级时中断几秒的就是它们）
grep '^IMAGE=' .env.example             # 最新一版的镜像名（仓库更新后）
```

- 「现在用的镜像」是容器正在运行的那个（第一行 `runs the image` 后面）。把它记下来，回滚（f）要用。
- 比的是冒号后面的标签（`8.5.13-20261122` 这样的）。标签相同就是已经最新：告诉用户，到此为止。镜像名前面有没有
  `ghcr.io/huangsen365/` 不算差别。
- 第一行下面出现 `the two differ`（容器运行的镜像和 `.env` 里写的不一样）时，先把这件事告诉用户，问清楚再继续。
- 告诉用户「最新一版」是从 Gitee 还是从 GitHub 看到的。
- 不是最新、要往下做时，对每个在 8.5 上的站点先执行一次 `scripts/site-status.sh <站点>`，记下错误日志的最后一行：
  升级后（e）拿它来分清哪些报错是新的。

**c. 取新镜像。** `scripts/fetch-image.sh`（同第 2 步；不带参数取的就是 `.env.example` 里那一版）。记下结尾
`next` 行里的完整镜像名；那一行也写着 d 要做的两件事。

**d. 换镜像（改动）。** 先问用户这台的流量摘掉了没有，并说明：重建容器的几秒钟里，b 里列出的在 8.5 上的站点
的 PHP 页面会报错（503，或者连接直接断开；演练环境里量到的是两三秒）；回滚办法是下面的 f。流量已经摘掉，或者用户明确说不摘、直接做，才往下：

```bash
sed -i 's|^IMAGE=.*|IMAGE=<c 里的完整镜像名>|' .env      # 只改这一行；不要把 .env 打印出来
scripts/deploy.sh <c 里的完整镜像名>                      # 重建容器、冒烟测试、检查连通；必须 RESULT: OK
```

`deploy.sh` 会说 `using the existing .env`：升级时这是对的（`.env` 就是这台自己的），不用再做第 3 步里的那个确认。

**e. 验证（只读）。** `scripts/site-status.sh` 第一行应该是新镜像。对 b 里每个在 8.5 上的站点：
`scripts/site-status.sh <站点>`（池在应答；错误日志里没有比 b 里记下的更新的报错），再像第 4 步 g.1 那样经 httpd
请求一次页面（演练环境里是 `tests/playground.sh status`，`memory_limit` 应该是 512M），并请用户测一下业务。通过后再
放回流量。`accepted conn` 随新容器从头计数，数字变小是正常的。

**f. 回滚（改动）。** 把 d 的两条命令里的镜像名换回 b 里记下的旧镜像，再执行一次。旧镜像还在这台机器上，不用下载。

多台服务器一台一台做：每台都从 a 开始（仓库和镜像都是每台各一份）。你直接运行在其中一台上、连不到下一台时，
请用户在下一台上把同一段提示词再贴一次。

升级后这台多出一个镜像（约 600 MB）和 `dist/` 里的一份离线包（约 200 MB）。旧的先留着以备回滚；汇报时告诉用户
它们还在，稳定之后要不要删（`docker rmi <旧镜像>`、`rm dist/php85-sidecar_<旧标签>.tar.gz*`）由用户定。

### 7. Composer

```bash
docker exec -it -u sshuser -w /var/www/<站点目录> php85-sidecar composer install --no-dev
```

以 sshuser 运行，文件属主才对。镜像里没有 git，只能装 dist 包。默认走腾讯云镜像，换镜像的办法见 README。

## 排查

| 现象 | 先看 |
|---|---|
| 拿不到镜像，`docker pull` 超时或被拒绝 | 不要反复拉：用 `scripts/fetch-image.sh`，它先走 Gitee；还是 `FAILED` 就按第 2 步在别的机器上下载再传 |
| `deploy.sh` 说 `is not on this host` | 这台还没有这个标签的镜像：先做第 2 步 |
| 切换后 502 / 503 | `scripts/site-status.sh <站点>`；`docker ps` 看 sidecar 是否在跑；`tests/smoke.sh` |
| 切换后 500 | `$LOG_DIR/<站点>-error.log`。多半是代码在 8.5 下的问题：先回滚，把报错给开发 |
| `File not found` / `Primary script unknown` | sidecar 里的 `/var/www` 和老容器的不是同一个目录：核对 `.env` 的 `WWW_DIR` |
| 已登录用户掉线 | `PHP74_LIB_DIR` 不是 php74 的 session 目录，见预检的 WARN |
| 文件写不进去 | 池用户不是 1000:1000，见预检 |
| 发了业务请求，`accepted conn` 却只涨了查询的次数 | 这台没有 `.inc`，或者 httpd 没有重载：看 `scripts/site-status.sh` 的第一行 |
| 某个函数突然能用或不能用了 | `disable_functions` 在 8.5 这边是全局一份，见 README「与 php74 的差异」 |

## 汇报

每完成一步，用几句话告诉用户：在哪台服务器上做了什么、检查结果是什么、怎么撤销、下一步是什么。整件事做完后
列出：哪些站点在哪些服务器上已经是 8.5、还没做的服务器、留下的备份位置（`backup/`、`staging/`）；升级过镜像的，
还有留在机器上的旧镜像和 `dist/` 里的离线包。

## 演练

在一台测试机上（不是跑真实站点的服务器，也不是已经部署了 sidecar 的服务器：`up` 会拒绝）可以把上面的流程先完整
走一遍，以 root 执行，做法和注意事项见 README「先演练一遍」：

```bash
scripts/fetch-image.sh          # 测试机上还没有镜像时（同第 2 步）
tests/playground.sh up          # 打印老容器名、站点、镜像名、验证用的 curl 命令
                                # 机器上有几个版本的镜像时指定一个：tests/playground.sh up <fetch-image 的 next: 行里的镜像名>
# 然后做上面的 1、3、4、5（要演练升级镜像，再做 6）：站点名 test.local，代码目录 test.local/public
tests/playground.sh status      # 站点地址和它现在的应答
tests/playground.sh down        # 清掉演练环境、演练部署的 sidecar、.env、staging/、backup/、日志
```

演练环境里要知道的：

- 验证用 `up` 打印的 `curl -s http://<地址>/index.php`（只有 http，只能在测试机本机访问）。每次应答的 `php` 都是
  8.5；切换前 `memory_limit` 是 128M（php74 的替身），切换后是 512M（站点的 8.5 池）。
- `lint-compare.sh` 会报一个 `NEW-8.5` 文件 `./legacy.php`，是故意放的，没有页面用它，告诉用户后继续。
- `up` 要构建一次演练用的老容器，会从 Docker Hub 拉 `centos:7`。国内的机器多半拉不到，`up` 会以 `RESULT: FAILED`
  结束并说明原因：把原因告诉用户，请用户先给 docker 配镜像加速，或者从别的机器 `docker save centos:7` 传过来
  `docker load`，然后再 `up`。不要自己换别的基础镜像。
- 做完一定执行 `tests/playground.sh down`。演练留下的 `.env` 如果被带到生产服务器上，`deploy.sh` 会照着它去找一个
  不存在的老容器。`down` 不删镜像和 `dist/`（sidecar 镜像、离线包、演练用的 `php85-e2e-httpd:el7-2`）：汇报时告诉用户
  这些还在，要不要删由用户定。
