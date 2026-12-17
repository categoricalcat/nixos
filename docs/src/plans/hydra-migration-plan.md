# Hydra CI and signed binary cache migration

Status: Phase 5 cleanup implemented and release-checked in worktree, 2026-12-17. Live Hydra CI, `yitaishi` remote builder, isolated Harmonia cache, Forgejo Actions cutover (`7a3d3a5d8af2`, `57/57`), `DEPLOY_GATE=hydra` `dry` CD (`0` builds), and live GC cycle (`107 -> 116 GiB` free, all 8 `nixos-*`/`deploy-*` closures verified post-GC) all passed. Deleted `ci/build.sh`, `modules/services/attic/{server,client,closure-keeper}.nix`, `packages/wipe-attic-cache.nix`, and `users/scripts/wipe-attic-cache.sh`; migrated `dr-recovery` VM test to Harmonia + SOPS signing key; updated all docs and added sorted per-job Hydra table + failed log tails to `.forgejo/workflows/ci.yml`. Next gate: deploy Phase 5 cleanup (`yirukou`, `yitaishi`, `yifuwuqi` + restart idle `forgejo-runner-yifuwuqi`), then verify next push + dry run and retire this plan (note: `yixiaoqing` and `yichuang` remain offline until next switch).

## Objective

Make Hydra the only scheduler for committed Nix CI builds. Retire the custom Forgejo build matrix and, once signed substitution and retention work independently, Attic. Keep Forgejo for Git, audits, maintenance and manual deployment. A successful build must be deployable without compiling it again.

## Current state

- [The flake](../../../nix/ci.nix) already exposes `hydraJobs`: all `x86_64-linux` checks (including packages and VM tests), five `nixos-<host>` systems and three `shell-<name>` environments. [Deployment](../../../nix/deploy.nix) covers four hosts; `yichuang` builds but does not deploy.
- [Forgejo CI](../../../.forgejo/workflows/ci.yml) runs on pushes to `main` and `develop` and manual dispatch. Despite the [pipeline guide](../services/ci-cd.md), there is no pull-request trigger. `ci/build.sh` splits evaluation between `yifuwuqi` and `yitaishi`, dispatches by attribute, publishes to Attic and pins outputs. Its `built` verdict counts successful requests, not compilations. [Lix output locks](https://git.lix.systems/lix-project/lix/src/tag/2.96.0/lix/libstore/build/derivation-goal.cc) allow reuse within one store; overlapping jobs do not establish duplicate compilation across machines.
- [CD](../../../ci/deploy.sh) reuses a 24-hour evaluation cache or evaluates the checkout, then checks the host's Attic `.narinfo`. That checks neither CI success nor the entire closure. `deploy-rs` also requests a separate activation wrapper. The [maintenance bot](../../../ci/auto-maintenance.sh) verifies an uncommitted archive in a sandbox, not a Git revision Hydra can fetch.
- [All five hosts](../../../modules/nix-settings.nix) trust Attic. Its GC window is three days; the keeper re-pushes active closures from CI roots every six hours. [November measurements](../hardware/new-compute-host-research.md) recorded `nix-eval-jobs` peaking at 13.6 GiB RSS + swap on `yifuwuqi`. Re-measure before removing split evaluation.

### Baseline capture, 2026-12-17

Recorded on `yifuwuqi`. Nothing was switched. Each Nix process ran in a user scope with `MemoryMax=10G` and `MemorySwapMax=0` (`memory.max=10737418240`, `memory.swap.max=0`). The scope was not OOM-killed. `MemAvailable` stayed about 11.6–12.3 GiB.

- Clean commit `8de71bad997e10f08c90d293e037f79fe4d8f599` (`lock`). `flake.lock` blob `5288e78ec2998d8be506ef9e4da099026d6cffc2` is the same in HEAD, the index, and the worktree.
- Both evaluations used `path:/nix/store/mwawi85fvhd2dwb0m4dalbqd1v2vql15-source?lastModified=1797505834&narHash=sha256-3ONrqm13O0TnICBBPfHIY1uAwgqqpl/ZAqmQgrd+XBY=&rev=8de71bad997e10f08c90d293e037f79fe4d8f599`. Pass 1 used the eval cache, including the four jobs kept from the interrupted run (`ai-gate`, `ai-policies`, `arr-vm`, `ast-grep`). Pass 2 set `eval-cache` false. The maps matched: 49 jobs, five rendered registries, four deploy profiles, `jobDiff` empty.
- This plan file is the only worktree change, so the dirty tree was not copied into a new source. The recorded clean store path stayed the evaluation input.
- Rendered `environment.etc."nix/registry.json".text` sha256 `9808e12e0d63b139a01e404fa53a06fda10374b2f70872ee3601fd32a3438dc5` on `yichuang`, `yifuwuqi`, `yirukou`, `yitaishi`, and `yixiaoqing`. Registry version 2. Every `self` entry is exact, from indirect `self`, to the pinned path, narHash, rev, and lastModified above.
- Fixture `omit-one-job` removed `nixos-yichuang` from a copy of the evaluated job set and threw `named mismatch: nixos-yichuang` (exit 1). The real `hydraJobs.nixos-yichuang` was evaluated again with `eval-cache` false and matched the recorded drv. `nix/ci.nix` was not edited.

Root `flake.lock` inputs at that blob:

| input             | rev                                        | narHash                                               |
| ----------------- | ------------------------------------------ | ----------------------------------------------------- |
| chaotic           | `4ed9408a13e986b14298fde73cbbb349a609e740` | `sha256-OQBH/nreLAL/YwO3zz3xxF2KZMHXGa2u7hvqoZcbPak=` |
| deploy-rs         | `0dda8bf218e333833cb7490fab343f86c5e26237` | `sha256-KFW8PbTm27l0LlIF98I5TprjrFcnWW5trr3DjbMG04U=` |
| dms               | `af24c026f207166f2491748c88747564df4c8c39` | `sha256-cprAIIPVEeaKcmds/99hMDXiCkPVCTsWWbyVHUoJYso=` |
| flake-parts       | `63bf28d1422cb81de4e64a29cb4c7b92ca5d97fc` | `sha256-Ljl9I/IJyDOIfWQtXod8f81JnDgc4HoveQrobekrtX4=` |
| git-hooks         | `98ad280009bf252197b1ea9f47830b1792c48659` | `sha256-qcyNjaO/v0malsq7dh6Q8xyRVg1Q5GuRKPokD8iQVCM=` |
| home-manager      | `e101d9a9c6366e12006d2e540d8491b6396fe568` | `sha256-thQ5ByiHf5zinfMJowaRq2KdJ9BIi/bqYUQ6l2/ZwkY=` |
| impermanence      | `fa627f4c8b8e92f58f58a73d99ee4e1304e64eb2` | `sha256-s0TeXWG5Ci75Y/Hzon0Z7NrN/fG773Rc54/z6oPFszQ=` |
| lanzaboote        | `69c7f74b872aae4f360bdd0050106e0fddfed7aa` | `sha256-Yb47Gb1KlSGsedQuAqdDz/NNr9goz9PI+uCBDybN9Cs=` |
| luciole           | `284f6d1dfcbaad1f9a6a44ac4f2f0e4b1c6d99ea` | `sha256-TfKjkZi1GoWGFcLOz9zyTIHilzwN0/C0A1QafXt2mTw=` |
| musnix            | `bd08173d4865aacb19f131bcdd6e159b1975716b` | `sha256-q2EkieIm+aIHSPPFAoTdWichIOdN6XBlxJ/HY+cBuRA=` |
| niri              | `9ee3e13b60643448228353097880521658b2fe0e` | `sha256-25q05zpF1sqOCxPPUG9DPPGd+EDW7SiAOWCzBWRS7r0=` |
| niri-float-sticky | `b3e79bd99bf99b993c3348f0051564f9d25f65e4` | `sha256-kQiZEjeviamwC/kUhc2p089cqNpjkcjzzIAv1UWW4tw=` |
| niri-spicy        | `1bfaa833dce073d53d9db72c2c12a77f452864eb` | `sha256-ICejOlb0pV71S2rc+TGRLAF8xZIrnbxikrBbRq2DEws=` |
| niri-unstable     | `87b894424e1e190517690de099542679a0eddb97` | `sha256-HBdZ+IRbdb74XDYTrJYAf0iVL8wj6y48eXt6D/otzes=` |
| nixos-wsl         | `6a2ea98aec4075b2f2c255c75727f77fee7783ff` | `sha256-v1KzB3kZJOVwoT+qkSR74HQUAibiY2IwQQ2b5mkOLv0=` |
| nixpkgs           | `0e38b80e89954d74990f056730ca713b6d95cdd6` | `sha256-Tc0WyYoS6/KxHqm+f/ooxVXN+gkCKskTbI52wMeiFdI=` |
| nixvim            | `7a670a66c735f4d27b61975625582d535ae85644` | `sha256-x3cu6AZKei3BG8NfQTQ0jX06tDyxgHGB1hl9WzNx1ug=` |
| noctalia          | `eb5fdb2fbfef43e19ff10a534484e714e583844b` | `sha256-WxQqawv1izGMi0lyIfLq/+siSynPmP8s6yaB5VqXN44=` |
| noctalia-plugins  | `21e572e96396b032b1c493f3686e5c68672d4f83` | `sha256-AQEHeqL1bsGZ/CZhgmmvIXBCsTBV6kz7/dUPZUHgMDI=` |
| smithay-spicy     | `dba9452b7a75896f69a12f961096e8d70c3b1020` | `sha256-7QR/kkg9Q9smd3wV++Vfeqzud9ZverxJ+vCU0oW/XNA=` |
| sops-nix          | `c60841d57ffe90c58b845298e873b63cca15afdd` | `sha256-FvrkC+tXHYwaAMUzBfKDwbQIvxBHfwhRmUEOt8Tr8gc=` |
| stylix            | `e58bc9045048a20e8e69198b698924c3eac045e5` | `sha256-36R2EmHGmBeV716Au00MlA5Jwnf3nPrmLb2u4BNghdQ=` |
| treefmt-nix       | `a6b1779a5e91ce6f4533c1dba3317c5f2d71510a` | `sha256-2Q/NnIZQfZPvRPTXRUA0+3CCPJ8MvgqtYmSM3Q+wz0s=` |
| umbriel           | `af6474ef1d3181679aec00c10964e366bcab0e17` | `sha256-TMv9MYdqNAxDhLYw0RFa67ZrFOfGrTOy4OGuqY0iew0=` |

Every job has one output, `out`. Pass 2 matched these paths.

| job                          | drvPath                                                                                                 | out                                                                                                 |
| ---------------------------- | ------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| ai-gate                      | `/nix/store/29qcs71dap331b0d6j6031r845ww5az4-check-ai-gate.drv`                                         | `/nix/store/g1zpnd8gqnr91fsn4ap7pj1gy5jp9nib-check-ai-gate`                                         |
| ai-policies                  | `/nix/store/m2s32qvrlrpcvn9cx265yygqdyz67pc7-check-ai-policies.drv`                                     | `/nix/store/l4x23jlfidsb4vfwqczdj7sp29h9bq02-check-ai-policies`                                     |
| arr-vm                       | `/nix/store/4a0yi2b21mgjjwiv66dc5q09bd6dyzdv-vm-test-run-arr-vm.drv`                                    | `/nix/store/vag2bmnr2k89vcjjlg894sk42pj0fjkm-vm-test-run-arr-vm`                                    |
| ast-grep                     | `/nix/store/ma15gjvcq74wx8z3pf57w9fs3d298qg9-check-ast-grep.drv`                                        | `/nix/store/h1jx7d0sf24zf0dqk5q8nhp4k1m0iwwv-check-ast-grep`                                        |
| contracts                    | `/nix/store/3cvi2p9l2np3ahzi4z9csn8p2lfsm8yw-check-config-contracts.drv`                                | `/nix/store/br1pv4rqhdq56ccz96frd32y7a6n70n7-check-config-contracts`                                |
| docs                         | `/nix/store/596x306aaw9zp2w5gwr321iahddw7skf-check-docs-build.drv`                                      | `/nix/store/nidr46idihicxhc725b3kzl07q99qqrh-check-docs-build`                                      |
| docs-links                   | `/nix/store/gsw7nrl444cv53mflqcv9mjkgkajdxi6-check-docs-links.drv`                                      | `/nix/store/swmdfq83x61n3z4kgxlq3bzigbla9iv6-check-docs-links`                                      |
| docs-registry-sync           | `/nix/store/s419w11fwhn4xp7sfv8jm1153ydmx47w-check-docs-registry-sync.drv`                              | `/nix/store/gy16p938j8mv4li40c3bmb6780wca1zq-check-docs-registry-sync`                              |
| dr-recovery                  | `/nix/store/k7873vfzv0mydmq9q58rfrldff0h1ik1-vm-test-run-dr-recovery.drv`                               | `/nix/store/dbx112rnaqhhdlzjfg8mm76yyd6qidbz-vm-test-run-dr-recovery`                               |
| dsh-auto-continue            | `/nix/store/kji916j9w2gwbf1xcq2zhv5nkaqviw4q-check-dsh-auto-continue.drv`                               | `/nix/store/gk5lv3ifzq5z8x6aii8x8sqg6fs7d7n6-check-dsh-auto-continue`                               |
| dsh-patch-compose            | `/nix/store/dcybmi8sszsw5pf1zzz6v022hnif51jm-check-dsh-patch-compose.drv`                               | `/nix/store/9siy8y6xx4gw2jg8nrmqr6585s10zzjj-check-dsh-patch-compose`                               |
| gateway-failover             | `/nix/store/hs1351sq5nsjb39880kxsf6da3win6rk-vm-test-run-gateway-failover.drv`                          | `/nix/store/lwfy8jxv086xiqbvd1cn24kml1zgd0jm-vm-test-run-gateway-failover`                          |
| nfs-v4-no-rpcbind            | `/nix/store/24vrcc46kcf833mzkccsbj9dvba36cz8-vm-test-run-nfs-v4-no-rpcbind.drv`                         | `/nix/store/3yx3wvlw7v2n1vncb70r4l0l3kjnhvnr-vm-test-run-nfs-v4-no-rpcbind`                         |
| nginx-confinement            | `/nix/store/cg7bwq4fn4q4qyd689x7z4qq6w42wsnm-vm-test-run-nginx-confinement.drv`                         | `/nix/store/bnlmx58x43lkx2amfj3njh9vzcx4aq4l-vm-test-run-nginx-confinement`                         |
| nix-unit-tests               | `/nix/store/ygvms4yx6rggfk40bh4jmf8qkxahp8xr-check-nix-unit-tests.drv`                                  | `/nix/store/5rjv6yp21afygnq6y3r50g5sgn603xqa-check-nix-unit-tests`                                  |
| nixos-yichuang               | `/nix/store/ksrywp36m4m74y64y4yzdmp9fy1knf20-nixos-system-yichuang-27.05.20261215.0e38b80.drv`          | `/nix/store/q485w2jpk4ds8x8swj675v10gsal4da0-nixos-system-yichuang-27.05.20261215.0e38b80`          |
| nixos-yifuwuqi               | `/nix/store/3q0l6abrfv9ws3gaqdvx4s0b1ql6wrcn-nixos-system-yifuwuqi-mesa-git-27.05.20261215.0e38b80.drv` | `/nix/store/w4y9xiyngqcm9b91d4k709k3rsny6fg7-nixos-system-yifuwuqi-mesa-git-27.05.20261215.0e38b80` |
| nixos-yirukou                | `/nix/store/w3nxkyj0abnz2s8bbrbknmijhpp5xgyj-nixos-system-yirukou-27.05.20261215.0e38b80.drv`           | `/nix/store/dq5a2hz1p13wgwh0jd6zzpjahcasskwl-nixos-system-yirukou-27.05.20261215.0e38b80`           |
| nixos-yitaishi               | `/nix/store/163bq3lz11ycn785wwp375qc7gqgq5zs-nixos-system-yitaishi-mesa-git-27.05.20261215.0e38b80.drv` | `/nix/store/vhcgc41sza2h0bqsh91ihxach1mwpm2b-nixos-system-yitaishi-mesa-git-27.05.20261215.0e38b80` |
| nixos-yixiaoqing             | `/nix/store/cvnx3khl64bnp9wwmzjn280b3qy9sbs9-nixos-system-yixiaoqing-27.05.20261215.0e38b80.drv`        | `/nix/store/y4f4k7kcik64lz7zv1nkq7wy1aqpgni8-nixos-system-yixiaoqing-27.05.20261215.0e38b80`        |
| package-ai-policies          | `/nix/store/srnz4gpdqvbqcssww5p1p619phx43pj9-ai-policies.drv`                                           | `/nix/store/vww9sbsffmx2hviinynv78hlx080cgyn-ai-policies`                                           |
| package-arr                  | `/nix/store/9iias8hnnppd5qmhfl17yykjrv1ad9z6-arr-0.1.0.drv`                                             | `/nix/store/9p9k5fm0izfi60c8070xbvvvrcvzgc4y-arr-0.1.0`                                             |
| package-eslint-env           | `/nix/store/54bw7dhb0w1dl3r3lhzqxli6f9sfaq01-eslint-env-1.0.0.drv`                                      | `/nix/store/iagfzy7rir1rvz9jxrw34ix9niphil44-eslint-env-1.0.0`                                      |
| package-firecrawl-mcp        | `/nix/store/08cqqa0v91h8ln930bn915b91gi93ynz-firecrawl-mcp-1.6.0.drv`                                   | `/nix/store/a93hcga1290dhwvadr5ji7iskj8d2kan-firecrawl-mcp-1.6.0`                                   |
| package-fluxer               | `/nix/store/jv55asr17pp31lnw5y9rblalygqxfczj-fluxer-latest.drv`                                         | `/nix/store/7zf1732kfgcfpqql4llyz6glkcz9kxl3-fluxer-latest`                                         |
| package-lock-to-changelog    | `/nix/store/rqa1h0n22z7a6kf0kkvs8fqmbqrcmr58-lock-to-changelog.drv`                                     | `/nix/store/jqsa62g7ci37fyhggh7ra8nb0j24py1s-lock-to-changelog`                                     |
| package-nxd-agent            | `/nix/store/yz3fjixd9db782zvs4ks2ap4agb8f718-nxd-agent.drv`                                             | `/nix/store/hr5bbld29yjc8vhcg09ajfqlbqvjv0pp-nxd-agent`                                             |
| package-nxd-agy              | `/nix/store/qj3hhnl23988blxvwyfp2mzx3kj8dssf-nxd-agy.drv`                                               | `/nix/store/0vjbmq6pjw6qbmdszpy37fwgwsaqcy7y-nxd-agy`                                               |
| package-nxd-antigravity      | `/nix/store/10cb0kkiphgx6hywsv2adisfjwl4bx06-nxd-antigravity.drv`                                       | `/nix/store/impjmjwsiac78pdii4ad6r98ylbw71p2-nxd-antigravity`                                       |
| package-nxd-commit-diff      | `/nix/store/arr8i2i1fiaci6gywkpywas0hk0ifi5s-nxd-commit-diff.drv`                                       | `/nix/store/zsgzi3rzmpg7x4ghcjd5ljfbxk0kjh78-nxd-commit-diff`                                       |
| package-nxd-cursor           | `/nix/store/vaaa6zcb8k90pdr132yd5a43wgzk2h35-nxd-cursor.drv`                                            | `/nix/store/kfw8kfjllh880m8mr2abvnxl3m919pii-nxd-cursor`                                            |
| package-nxd-opencode         | `/nix/store/jsd5fwjrsqn5qg4vbdv4g3xsj9wn9h42-nxd-opencode.drv`                                          | `/nix/store/g4wqqm196br0aj830m4c1an41klq24n4-nxd-opencode`                                          |
| package-secrets              | `/nix/store/r88kvnrazzniyhs02s91974q39yfm07q-secrets.drv`                                               | `/nix/store/z5rnqsxl07d8nb9yabfjbpjgw99ibyzh-secrets`                                               |
| package-seenix               | `/nix/store/w8i7rbcxhvhdw9zc6iaxdkl19k7a1x4a-seenix.drv`                                                | `/nix/store/r47f2vv0v17m8mzfddnzp74r6z7sgyh3-seenix`                                                |
| package-typst                | `/nix/store/1z28hp8ralywdswi8fd0v77ypkw4g00r-typst-render-0.1.0.drv`                                    | `/nix/store/fcxf9xdm05ryz3cn9jd0cba5mmyjjvwa-typst-render-0.1.0`                                    |
| package-update-hashes        | `/nix/store/ywlamnwd1q2r314gmz9cgzc887jclpa3-update-hashes.drv`                                         | `/nix/store/kb2i04134cbcjlzxyick32h3kfv3zbay-update-hashes`                                         |
| package-zero-parades         | `/nix/store/5nwcldyj3qijqrl840fg8jcpy4d3dddg-zero-parades-0.1.0.drv`                                    | `/nix/store/dxyfv39965n1ml4hlmpm6zq700iykd98-zero-parades-0.1.0`                                    |
| pq-mtls-interop              | `/nix/store/q4mf37spdyv4j85r4yc7r93j4r51invs-check-pq-mtls-interop.drv`                                 | `/nix/store/z39wb2w2a97v86xz9b5wyi27wmb7q67a-check-pq-mtls-interop`                                 |
| secrets-leak                 | `/nix/store/0rkqy3kr7rhwhxghf9ypfli4pw562lv4-check-secrets-leak.drv`                                    | `/nix/store/lk8c0f38qiv0fx75kjr4h7jf9y4hrxmc-check-secrets-leak`                                    |
| service-confinement          | `/nix/store/2mi7hf0sj14b2xy96ismpz57srx1b027-vm-test-run-service-confinement.drv`                       | `/nix/store/fayzlfhnwnbapdbn1x3xs0kcb5y9159m-vm-test-run-service-confinement`                       |
| shell-default                | `/nix/store/d953ib1lmy8zxr35m80nqgih65q6z7n3-nix-shell.drv`                                             | `/nix/store/gb3fsn8a0l4axk6paigvm95myf68d2ls-nix-shell`                                             |
| shell-nxd                    | `/nix/store/xxqfcb4hgi0gvn4398lzw15gvd5cp29w-nix-shell.drv`                                             | `/nix/store/4wyhaz9xnfags7zwb039y61kgi023nyw-nix-shell`                                             |
| shell-sandbox                | `/nix/store/r71w4wrjspc981mk7kllfnjxrhwdk19n-nix-shell.drv`                                             | `/nix/store/ddjrr816c1l534shvchxwnbj1sg4rc5j-nix-shell`                                             |
| sillytavern-settings-overlay | `/nix/store/mdcs05rxa1gacs9c3r7masm2ghi81fa7-check-sillytavern-settings-overlay.drv`                    | `/nix/store/3cm8yjhki8k34rlz2xhqdk29qzx15v7g-check-sillytavern-settings-overlay`                    |
| sillytavern-theme-font       | `/nix/store/x49zzmpn64xklxirh6r9fn0fps8ikq3b-check-sillytavern-theme-font.drv`                          | `/nix/store/si672h60j4brjcqqqqgqk53xsclvwkhb-check-sillytavern-theme-font`                          |
| stylelint                    | `/nix/store/zn546znggwhf25j5jd58qy370s08shb9-check-stylelint.drv`                                       | `/nix/store/gj1gb1cvabmgx040zd0qzn0kiidv9lrp-check-stylelint`                                       |
| treefmt                      | `/nix/store/s72mdpqbaw38jnbkflki1d4zgsh8cdxc-treefmt-check.drv`                                         | `/nix/store/ap31i3z508d400324gzsrzyblwwl4h0w-treefmt-check`                                         |
| yijia                        | `/nix/store/5q38hr0m5lm4ksgpyayw05nfbqac8ak9-check-yijia-eval.drv`                                      | `/nix/store/h64xw6nii0s3jlh62hlvp0qkswif9awl-check-yijia-eval`                                      |
| yirukou-storage              | `/nix/store/n26vz53ayk67mdjid2sa27iiz2bygwlk-vm-test-run-yirukou-storage.drv`                           | `/nix/store/766ygr2gv0iqpf30d8zzlfdzsl5bk5i5-vm-test-run-yirukou-storage`                           |

`deploy.nodes.<host>.profiles.system.path` is the deploy-rs activatable wrapper. The host profile path remains `/nix/var/nix/profiles/deploy-rs`. `yichuang` is built and is not deployed.

| host       | drvPath                                                                                                             | outputPath                                                                                                      |
| ---------- | ------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------- |
| yifuwuqi   | `/nix/store/wl0b7h47xd6j0666y29iv40nsn9gfwdg-activatable-nixos-system-yifuwuqi-mesa-git-27.05.20261215.0e38b80.drv` | `/nix/store/64dnlj385gxl9h4l16d7ajfh3hr0phfp-activatable-nixos-system-yifuwuqi-mesa-git-27.05.20261215.0e38b80` |
| yirukou    | `/nix/store/0cxxsi4wg3v26h6cwz2j4zcp13kaqf1f-activatable-nixos-system-yirukou-27.05.20261215.0e38b80.drv`           | `/nix/store/pv4hc8p2z64zfkna6rfqls0rzcd0v3sd-activatable-nixos-system-yirukou-27.05.20261215.0e38b80`           |
| yitaishi   | `/nix/store/7y3absida8qcsvimmxid5ww781bz161k-activatable-nixos-system-yitaishi-mesa-git-27.05.20261215.0e38b80.drv` | `/nix/store/1snjknaxjc02y0pn584ib2dggyy9mnml-activatable-nixos-system-yitaishi-mesa-git-27.05.20261215.0e38b80` |
| yixiaoqing | `/nix/store/pi180hv3w67b7nzvxr3p6yix1xhyjvcl-activatable-nixos-system-yixiaoqing-27.05.20261215.0e38b80.drv`        | `/nix/store/zmcqvsgsaqfifbs1kzwlyfx82ssfaf4v-activatable-nixos-system-yixiaoqing-27.05.20261215.0e38b80`        |

### Evaluation time, 2026-12-17

Recorded on `yifuwuqi` with no memory cap and no memory cgroup around nix. Nothing was switched. One `nix eval` at a time. No build of `package-arr`, `arr-vm`, or `nixos-yifuwuqi` was started. An earlier series ran inside a client `systemd-run` scope; those figures are not this checkbox.

`ai-ssh yitaishi hostname` returned `yitaishi` (exit 0). `nix-daemon.socket` was `active`. No live builder session was observed. The offline condition was not created.

Cold is `--option eval-cache false`. Warm is the next eval of the same pinned installable with `--option eval-cache true`. Pin: `path:/nix/store/mwawi85fvhd2dwb0m4dalbqd1v2vql15-source?lastModified=1797505834&narHash=sha256-3ONrqm13O0TnICBBPfHIY1uAwgqqpl/ZAqmQgrd+XBY=&rev=8de71bad997e10f08c90d293e037f79fe4d8f599`. Peak is uncapped VmHWM of the nix process tree. Enabling the cache did not shorten these evals.

| job            | cold     | cold peak                     | warm     | warm peak                     |
| -------------- | -------- | ----------------------------- | -------- | ----------------------------- |
| package-arr    | 1001 ms  | 235737088 bytes (224.8 MiB)   | 1001 ms  | 238317568 bytes (227.3 MiB)   |
| arr-vm         | 4231 ms  | 639991808 bytes (610.3 MiB)   | 4112 ms  | 645226496 bytes (615.3 MiB)   |
| nixos-yifuwuqi | 27412 ms | 3691081728 bytes (3520.1 MiB) | 26957 ms | 3690196992 bytes (3519.2 MiB) |

`nix-store --query --requisites` on the evaluated drv, without building:

| request        | drv                                                                                                     | requisites | hits of `arr-0.1.0.drv` |
| -------------- | ------------------------------------------------------------------------------------------------------- | ---------- | ----------------------- |
| package-arr    | `/nix/store/9iias8hnnppd5qmhfl17yykjrv1ad9z6-arr-0.1.0.drv`                                             | 1748       | 1                       |
| arr-vm         | `/nix/store/4a0yi2b21mgjjwiv66dc5q09bd6dyzdv-vm-test-run-arr-vm.drv`                                    | 6513       | 1                       |
| nixos-yifuwuqi | `/nix/store/3q0l6abrfv9ws3gaqdvx4s0b1ql6wrcn-nixos-system-yifuwuqi-mesa-git-27.05.20261215.0e38b80.drv` | 15056      | 1                       |

The three requests name one shared derivation, `9iias8hnnppd5qmhfl17yykjrv1ad9z6-arr-0.1.0.drv`. Whether a builder executed it is unknown: there is no build log.

| quantity                         | builder socket active                                              | builder offline                                               |
| -------------------------------- | ------------------------------------------------------------------ | ------------------------------------------------------------- |
| cold and warm eval time and peak | measured above, on `yifuwuqi`, with no build dispatched            | unknown. The socket stayed active; this gate did not stop it. |
| queue wait                       | unknown. Hydra has no queue for this SHA, and no build was queued. | unknown. Not observed.                                        |
| executed derivations by builder  | unknown. No derivation was executed and no builder log was read.   | unknown. Not observed.                                        |
| cache transfers                  | unknown. No substitute transfer was performed.                     | unknown. Not observed.                                        |
| retained bytes                   | unknown. Outputs were not realized.                                | unknown. Not observed.                                        |

### Phase 2 VM compatibility findings, 2026-12-17

Tested in disposable VMs via `nix build --no-link -L .#checks.x86_64-linux.hydra-ci` (locked nixpkgs `0e38b80e8995`, Hydra `0-unstable-2026-12-10` rev `2485b9e7dee7`, no host changes).

- **Lix 2.96.0 (`pkgs.lixPackageSets.lix_2_96.lix`, current fleet `nix.package`) — BLOCKED on build dispatch:**
  - PostgreSQL socket initialization (`hydra-init` as sole DB owner) and `systemctl restart postgresql.service` recovered cleanly; `hydra-init`, `hydra-queue-runner`, `hydra-evaluator`, `hydra-server`, `hydra-notify`, and both local/remote `hydra-builder` gRPC connections (`192.168.1.1:50051`) came back up.
  - `hydra-evaluator` evaluated the locked flake (`type = 1`, `path:/nix/store/...-hydra-ci-flake`) and queued 2 jobs (`recorded 2 jobs in 0 s`, evaluation 1).
  - `hydra-queue-runner` failed in its queue monitor loop when talking to Lix 2.96.0's `/nix/var/nix/daemon-socket/socket`: `Daemon(DaemonError { context: DaemonErrorContext { operation: None, fields: ["protocolVersion"] }, kind: UnsupportedVersion(ProtocolVersion(1, 35)) })`.
  - Root cause (verified in `harmonia-v3.3.0` `harmonia-protocol/src/version.rs` and [nix-community/harmonia#643](https://github.com/nix-community/harmonia/pull/643)): both `hydra-queue-runner` and `hydra-builder` link `harmonia-store-remote-3.3.0` / `harmonia-protocol-3.3.0`, which hardcodes `PROTOCOL_VERSION_MIN = 1.37` (Nix 2.24+). Lix 2.96.0 speaks protocol `1.35`. Note that `harmonia-cache` 3.3.0 reads `/nix/var/nix/db/db.sqlite` directly without `nix-daemon`, so the blocker is specifically `hydra-queue-runner` and `hydra-builder`.
- **Nix 2.35.6 (`pkgs.nix`, post-decision fleet `nix.package`) — PASSED (`43.50s` full Phase 2.1–2.3 VM script, `/nix/store/r55p36vl2qm1jig32pq7laqmpc8yli4z-vm-test-run-hydra-ci`):**
  - Fleet migrated from Lix 2.96.0 to `pkgs.nix` (`2.35.6`, `nix-eval-jobs` 2.35.4, `nix-fast-build` 2.1.0); live switch verified on `yifuwuqi`, `yitaishi`, and `yirukou` (`nix-daemon.socket` active, 0 failed units).
  - **2.1**: PostgreSQL init + restart (`hydra-init` sole DB owner), locked flake eval, `local-job` on `coordinator`, `remote-job` on `builder`.
  - **2.2**: Trusted Ed25519 upstream substitution (`sub-job` substituted via `type = 1`, `0` builder executions, builder script `exit 1`); `kvm-job` & `offline-kvm-queued` routed strictly to `builder`; `builder` stop -> local progress on `coordinator` (`offline-local-progress`) while `offline-kvm-queued` stayed queued (`finished = 0`) -> `builder` restart & recovery; no recursive offloading (`coordinator` had `nix.distributedBuilds = true` with unreachable `192.0.2.1` trap, 0 attempts; confirmed `hydra-builder/src/state.rs` sends `builders = ""`); failed dep (`broken-dep` `buildstatus = 1`, `dependent-on-broken` `buildstatus = 2`) isolated from `independent-ok` (`0`); real `hydra-builder.service` journals across both VMs counted `shared-dep = 1` across 3 consumers & replay, `consumer-a = 1`, `consumer-c = 1`, `sub-job = 0`.
  - **2.3**: Real `services.forgejo` (`sqlite3`) + Git repo (`develop`, `checkinterval = 0`): missing/bad `X-Gitea-Signature` rejected `401`; real signed Forgejo push webhooks triggered `POST /api/push-gitea` for flake jobsets (`me.flake like '%$url%'`); `GET /eval/<id>` exposed exact locked `?rev=<40-hex-sha>` in `eval.flake` across commits `sha1` & `sha2`; `GET /eval/<id>/builds` exposed `drvpath`, `buildoutputs`, `finished`, `buildstatus`, including reused build `always-same` (`id` preserved, `1` total execution). Confirmed in source (`GiteaStatus.pm:55`) and live in VM (`[]` on `/commits/<sha1>/statuses`, `0` `hydra-notify` posts) that built-in `GiteaStatus.pm` reads only `jobsetevalinputs` and **does not support flake jobsets** — Phase 3 needs a small status reporter consuming `eval.flake` + `/eval/<id>/builds` (validated against real Forgejo `POST /api/v1/repos/.../statuses/<sha2>` -> `201 Created`, combined status `success`). Note from `hydra-evaluator/src/ingest.rs:212-239`: an eval with zero changed drvs (`hasnewbuilds = 0`) writes no `jobsetevalmembers` and is omitted by `/evals`; our real flake embeds `self` in `registry.json` on every commit so every real commit has `hasnewbuilds = 1`.
- **Native cache & PostgreSQL restart findings (for Phase 3):**
  - `Hydra::Controller::Root::narinfo` (`Root.pm:521`) + `Hydra::View::NARInfo` (`NARInfo.pm:64`) support `binary_cache_secret_key_file`, but serve and sign **every path in `machineLocalStore()`** (`/nix/store`), violating Decision 4 ("Never sign the shared host's arbitrary store paths"). Phase 3 will target an isolated CI store (e.g., `services.harmonia.cache` or isolated destination store) rather than signing `yifuwuqi`'s shared host store.
  - In pinned nixpkgs, `hydra-ws.service` and `hydra-ad-hoc.service` use `after = [ "hydra-init.service" ]` without `requires = [ "hydra-init.service" ]` and bind-mount the single socket file `/run/postgresql/.s.PGSQL.5432` via `ReadWritePaths`. Across `systemctl restart postgresql.service` they stay alive with broken DB connections against the unlinked socket inode (`hydra-ad-hoc` will stay disabled in production per Decision 5; `hydra-ws` will need `requires = [ "hydra-init.service" ]` or directory bind if enabled).

### Maintenance budget

Baseline `5b23be1`: 2,037 physical lines including comments and blanks. Count `ci/*.sh`, `.forgejo/workflows/*.yml`, `nix/{ci,deploy}.nix`, `modules/{distributed-builds,services/forgejo-runner}.nix`, `modules/services/attic/*.nix` and both `wipe-attic-cache` files (16 files).

- Remove `ci/build.sh` (513), the three Attic modules (217) and the wipe script and package (52): **782 gross lines**, including 551 Bash lines.
- Earlier estimate: 1,449–1,699 production lines after migration, plus 250–400 new test lines. These are estimates, not measured savings.
- Target at least 20% less maintained production code: **1,629 lines or fewer**. Charge every new module, adapter and net change in shared files to the baseline. Report tests and documentation separately. Review a miss before cutover; never drop checks to meet the budget.
- **Measured pre-cutover count (2026-12-17) — BUDGET MISS (review required before cutover):**
  - New production code: **2,690 lines** (`modules/services/hydra/*.nix` + `rules/hydra.yml`: 540; `packages/hydra-bridge` prod TS+Nix: 2,150).
  - Shared production net diff: **+62 lines** (`flake.nix`, `hosts/*/services.nix`, `modules/addresses/hosts.nix`, `modules/common.nix`, `modules/nix-settings.nix`, `modules/services/monitoring/prometheus.nix`, `modules/services/nginx/local-ingress.nix`).
  - Baseline 16 files current total: **2,201 lines** (`+164` vs `5b23be1`, `+157` Hydra-only; includes both the legacy Attic path and opt-in `DEPLOY_GATE=hydra` in `ci/deploy.sh` until Phase 5).
  - Projected post-Phase-5 production LOC (after removing the 6 full files = `-782`, before trimming inline legacy Attic/matrix blocks in `ci/deploy.sh`, `ci/lib.sh`, `.forgejo/workflows/ci.yml`, `forgejo-runner.nix`): **4,171 lines** (`+2,542` over the `1,629` target; `4,164` Hydra-only). Cause: upstream Hydra lacks both flake `GiteaStatus` support and CI-scoped cache signing, requiring TypeScript `packages/hydra-bridge` (jobset reconciler, exact-SHA Forgejo reporter, isolated Harmonia SQLite closure sync, and Ed25519 `.narinfo` CD gate).
  - Tests reported separately: **2,892 new lines** (`packages/hydra-bridge/*.test.ts`: 920; `nix/checks/contracts/hydra.nix` + `nix/checks/hydra-{ci,cache,cd}-test.nix`: 1,972) plus `+70` net in existing check files.
- **Final measured Phase 5 count (2026-12-17, owner-approved):**
  - Baseline 16 files after Phase 5 cleanup (6 files deleted: `ci/build.sh`, `modules/services/attic/{server,client,closure-keeper}.nix`, `packages/wipe-attic-cache.nix`, `users/scripts/wipe-attic-cache.sh`; 10 files remaining): **1,321 lines** (`-716` vs `5b23be1`'s `2,037`).
  - New Hydra production files (`modules/services/hydra/*.nix`, `rules/hydra.yml`, `packages/hydra-bridge` prod TS+Nix): **3,013 lines** (`616` Nix/YAML + `2,397` TS/package).
  - Total maintained CI/cache production LOC (baseline scope + new Hydra production): **4,334 lines** (owner accepted the `packages/hydra-bridge` TypeScript footprint for exact-SHA flake attribution, isolated Harmonia SQLite indexing, and Ed25519 CD gate verification).
  - New Hydra test files (`packages/hydra-bridge/*.test.ts`: `1,100`; `nix/checks/contracts/hydra.nix` + `nix/checks/hydra-{ci,cache,cd}-test.nix`: `2,031`): **3,131 lines**.

### Phase 3–4 verification evidence, 2026-12-17

- **Evaluation:** `nix flake check --no-build` exit 0; `contracts` (`hydra-ingress`, `hydra-coordinator`, `hydra-builder`, `nix-cache-client`, `hydra-maintenance`), `nix-unit-tests` (`testHydraJobsDeployWrappers`, `testHydraJobsCollisionRejected`), `treefmt`, `ast-grep`, `secrets-leak`, `docs`, `docs-links`, `docs-registry-sync` all passed.
- **Fixture / unit:** `package-hydra-bridge` (Node 26 native TypeScript, strictest `tsc`, `eslint` + `prettier`, 21/21 `node:test` including 100-case duplicate/reordered delivery replay for status and CD gate, Ed25519 `.narinfo` signature + partial-cache rejection, SQLite recursive-CTE closure sync, and `installCheckPhase` ESM graph check).
- **VM:**
  - `hydra-ci` (`51.93s`): Nix 2.35.6, PostgreSQL restart, local/remote gRPC + KVM routing + builder offline/recovery + zero recursive offload, trusted substitution, deduplication, signed Forgejo webhooks, `hydra-bridge sync-jobsets`/`trigger`/`report` with clean-checkout parity, duplicate/reordered deliveries, two quick pushes.
  - `hydra-cache` (`45.60s`): `init-cache` cold start, `sync-cache` via read-only SQLite recursive CTE, fresh client store with builds disabled fetching full signed system/wrapper/package/shell + `.drv` closures pre-GC and post-GC (`+25h` clock advance past `hydra-update-gc-roots`'s 24h grace window), 404 on unrelated local/bot/expired paths, wrong-key and missing-reference rejection; disk metrics `before=3373678962B after_builds=3373691578B after_gc=2163593106B cache_db=49152B`.
  - `hydra-cd` (`45.41s`): real `ci/deploy.sh` with `DEPLOY_GATE=hydra`, `deploy-rs` (`deploy` + `activate-rs` + `magicRollback`), per-host failure isolation (`yixiaoqing` blocked while `yitaishi` + `yifuwuqi` pass), `yifuwuqi` sorted last, dry-activate, closure diff, live `switch`, `.drv` transfer to remote `yitaishi`, `boot` staging, rollback to `rev1`, and `0` new `nix-daemon` builds on both VMs during deployment.
  - Regression VMs: `nginx-confinement`, `dr-recovery`, `arr-vm` all passed.
- **Live:** Nix 2.35.6 deployed on `yifuwuqi`, `yitaishi`, and `yirukou` (0 failed units). Hydra coordinator, remote builder, isolated Harmonia cache, Forgejo status reporting, and `DEPLOY_GATE=hydra` remain inactive pending owner rollout approval.

## Decisions

1. **One job definition.** Keep `hydraJobs` as the source of truth. Derive builder capabilities and weights from the [host registry](../../../modules/addresses/hosts.nix) and [build configuration](../../../modules/distributed-builds.nix). Keep ordinary distributed Nix builds for developers. Do not port shell partitioning, retries, per-job state or GC bookkeeping into another orchestrator.
1. **One coordinator, two builders.** `yifuwuqi` runs the evaluator, queue, UI, existing PostgreSQL instance and a local builder. Prefer `yitaishi` when online. The [locked nixpkgs](../../../flake.lock) revision `0e38b80e8995` uses `services.hydra-builder` over gRPC, not `buildMachinesFiles` (`nixos/modules/services/continuous-integration/hydra/{default,builder}.nix`). Start with one concurrent jobset; measure memory per evaluation separately.
1. **Separate build identity from availability.** For a clean repository revision, compare `job name → (drvPath, named output paths)` with the flake. Keep evaluation errors explicit. A reused build counts only through membership in that revision's evaluation. A green branch tip, matching job name or cache hit alone never authorizes deployment.
1. **One signed cache for clients.** Prefer the [coordinator store](https://nixos.github.io/hydra/architecture.html#destination-store) with Hydra-managed roots. [Cache publication](https://nixos.github.io/hydra/configuration.html#populating-a-cache) does not establish that the pinned server supplies signed HTTP substitutes. Test native serving first; otherwise test `services.harmonia.cache` over an isolated CI store. Never sign the shared host's arbitrary store paths. Keep Attic if neither passes.
1. **Separate trust.** Keep the Hydra UI and live logs behind [Authelia on `yirukou`](../services/dns-and-proxy.md). Give Nix clients a separate read-only, network-restricted cache endpoint. Keep queue administration local and authenticate builder traffic over the mesh. No deploy credentials in Hydra, signing material in builds, or trusted Hydra ad-hoc socket in the bot sandbox.
1. **Standard Nix 2.35.6 (`pkgs.nix`).** Migrate the fleet from Lix 2.96.0 back to nixpkgs default Nix 2.35.6 (`pkgs.nix`, `pkgs.nix-eval-jobs` 2.35.4, `pkgs.nix-fast-build` 2.1.0) because pinned `hydra-queue-runner` and `hydra-builder` require daemon protocol `>= 1.37` (`harmonia-protocol-3.3.0`). Store DB schema remains `10` for safe rollout and rollback.
1. **Phase 1 contract & TypeScript tooling (2026-12-17).** Attic readers/writers are fleet-only (no external transition); Forgejo requires a single `ci/hydra` commit status; manual triggers allow branches only (`main`, `develop`); rollback window is 3 retained evaluations / 7 days. `packages/hydra-bridge` uses zero-dependency Node 26 TypeScript (matching `packages/arr` and `packages/firecrawl-mcp`) rather than Python. `pkgs.nix-fast-build` is retained for `ci/auto-maintenance.sh`'s Git-free `bwrap` sandbox verification without granting new trust.
1. **Rollout & cutover decisions (2026-12-17).** Owner approved: (a) enable `yi.services.nixCache.client` (`secrets/keys/nix-cache.pub`) across all 5 hosts in config now and deploy the 3 online hosts (`yirukou`, `yitaishi`, `yifuwuqi`) while `yixiaoqing`/`yichuang` are offline; (b) drive both Hydra triggering and Forgejo commit status from `.forgejo/workflows/ci.yml` (`hydra` job calling `hydra-bridge trigger --username forgejo-trigger` + `hydra-bridge wait --expected-jobs`) using a least-privilege `eval-jobset`-only Hydra user (`tokens/hydra-trigger-password`), avoiding both `/api/push-gitea` (preserving Authelia on `forgejo.aset.love`) and any static Forgejo PAT / `hydra-status-report` timer; (c) accept the `packages/hydra-bridge` maintenance LOC footprint (~4,171 projected post-Phase-5 prod LOC vs 1,629 target) and proceed to cutover.

## Phases

### 1. Establish the comparison before implementation

- [x] `(AI)` Capture a green, clean SHA, locked inputs, complete job map, rendered registry and four deployment profile paths. Compare two evaluations of the **same** SHA: [the registry](../../../modules/nix-settings.nix) embeds `self`, so source metadata matters. Omit one job in a fixture, require a named mismatch, restore and rerun green.
- [x] `(AI)` Record cold and warm evaluation time, peak memory, queue wait, executed derivations by builder, cache transfers and retained bytes with `yitaishi` online and offline. Distinguish `package-arr`, `arr-vm` and `nixos-yifuwuqi` requests from actual executions of their shared dependency. Record missing measurements as unknown.
- [x] `(User)` Confirm external Attic readers and writers, required Forgejo status names, supported manual refs and the rollback window before changing their contracts.

### 2. Test compatibility in disposable VMs

- [x] `(AI)` Add a `hydra-ci` check via [integration checks](../../../nix/checks/integration.nix), starting from the pinned `nixos/tests/hydra` fixture. Exercise the fleet's Nix (`2.35.6` after Lix `2.96.0` failed protocol `1.35 < 1.37`), a locked flake, PostgreSQL socket initialization and restart, a local build and a remote build. Give database creation to one owner: do not provision Hydra's local database again via `pgDatabases`.
- [x] `(AI)` Exercise trusted upstream substitution, KVM job routing, builder disconnection and recovery. Require local progress without `yitaishi`, no recursive offloading, and no second execution of a completed shared output on replay. Test a failed dependency and an independent successful job. Count executions, not Hydra rows.
- [x] `(AI)` Check the pinned [Hydra API](https://nixos.github.io/hydra/api.html) for flake revision, evaluation membership, output paths and terminal status, including reused builds. Test signed [Gitea webhooks](https://nixos.github.io/hydra/webhooks.html#gitea) and status reporting against Forgejo. Do not assume a Git-input plugin supports flake jobsets. Stop if exact revision attribution is unavailable.

### 3. Replace orchestration and qualify the cache

- [x] `(AI)` Configure `develop` and `main` jobsets, manual requests, resource limits, backup/restore, alerts and ingress. Reuse the registry for ports and routes. Update the [fleet contracts](../../../nix/checks/contracts/default.nix) for unit inventory, listeners, trust and deployment coverage. Verify rendered units and nginx config; no new WAN listener.
- [x] `(AI)` Add `deploy-<host>` jobs from the existing `deploy.nodes` profile paths for the four wrappers only. Reject naming collisions. Compare Hydra and a clean checkout at each tested SHA; require all original jobs plus the declared additions. Missing or failed jobs prevent a green CI status. Test duplicate events, reordered deliveries and two quick pushes. Keep any Forgejo adapter limited to triggering and reporting.
- [x] `(AI)` In a fresh client store with builds disabled and only the proposed cache enabled, fetch full signed system, wrapper, package and shell closures before and after GC. Check retained rollback revisions, `.drv` availability for CD and reclamation of expired fixtures. Reject wrong signatures, missing references and unrelated local or bot-only paths. Measure disk growth with Hydra's `keep-outputs` and `keep-derivations`.

### 4. Preserve deployment and maintenance behavior

- [x] `(AI)` Replace the SHA-file and `in_attic` lookup with one per-run result keyed by repository, revision and host. Separate fetching from the decision. Require successful matching system and wrapper jobs, path parity and usable signed closures. Missing, stale, ambiguous, malformed or unavailable results block that host before activation. Never fall back to compiling in CD.
- [x] `(AI)` Replay fixed API fixtures in different orders and with duplicates; the selected paths or rejection must not change. Test a wrong SHA with identical outputs, a partial cache and mixed host success. In VMs exercise [manual CD](../../../.forgejo/workflows/cd.yml), dry activation, closure diff, switch/boot, rollback, `.drv` transfer, per-host isolation and `yifuwuqi` last. Require zero new builds during deployment.
- [x] `(AI)` Keep `flake-checker` and Trivy in Forgejo. Preserve Git-free sandbox verification, repair and protected-path checks for unpublished bot changes. Delegate committed builds to Hydra; remove `nix-fast-build` only if an isolated replacement covers pre-publication failures without granting new trust.

### 5. Retire the old path after live acceptance

- [x] `(AI)` Remove the disabled matrix, `ci/build.sh`, `ci-build` packaging, CI SSH evaluation and temporary result cache. Drop obsolete helpers from `ci/lib.sh`; keep deployment logic out of the scheduler. Preserve operator deploy and non-CI build paths.
- [x] `(AI)` Remove Attic server, client, trust, publishing, keeper, GC timer and wipe tooling. Update registry, monitoring, recovery fixtures, bootstrap and service guides. Recount production and test LOC and repeat the release checks below.

## Rollout order

Complete phases 1–4 in isolation. Keep new triggers and the CD gate inactive until handoff. At each user gate, provide one exact action and wait for confirmation. Record the result here before advancing.

- [x] `(AI)` Review projected LOC and resource use. Require `nix fmt -- --fail-on-change`, `nix flake check --no-build` and `nix build --no-link .#checks.x86_64-linux.{contracts,nix-unit-tests,hydra-ci,nginx-confinement,dr-recovery,arr-vm,docs,docs-links,docs-registry-sync}`. Record evaluation, fixture, VM and live evidence separately.
- [x] `(User)` Confirm a recoverable backup and known-good runner generation. *(Done 2026-12-17: `systemctl start postgresqlBackup-hydra.service` wrote `/var/backup/postgresql/hydra.sql.gz` (`7.5K`) alongside `authelia.sql.gz` (`11K`); pre-Hydra known-good runner generation on `yifuwuqi` is `system-1550-link` -> `/nix/store/cjdrc90kzc10ybs4js01c81ffrj6s9ij-nixos-system-yifuwuqi-mesa-git-27.05.20261215.0e38b80`, `deploy-rs-108-link`.)*
- [x] `(User)` Provision runtime credentials before deploying the coordinator. *(Done 2026-12-17 via `bash secrets/scripts/ensure-hydra-keys.sh`: ingested `tokens/hydra-{builder,webhook,admin-password}` and `keys/nix-cache-signing`, wrote `secrets/keys/nix-cache.pub` = `nix-cache.aset.love-1:ASQpnHhaFT84+nTV8+GzC0siJwJCKWn07sXRcSyFYMM=`, synced `yifuwuqi` `/persist/keys/sops/secrets.yaml`.)*
- [x] `(User)` Deploy `yifuwuqi` with the local builder first. Keep existing CI authoritative. *(Done 2026-12-17: `/nix/store/2z2m5bv5yilsas4warfillppgycb1kj8-nixos-system-yifuwuqi-mesa-git-27.05.20261215.0e38b80`, 0 failed units, local `hydra-builder` registered over Tailscale gRPC, `hydra-cache-sync` succeeded on live WAL Nix DB, Prometheus targets `hydra-queue-runner`/`hydra-notify`/`nix-cache` up, `reportStatus.enable = false`, `DEPLOY_GATE=attic`.)*
- [x] `(AI)` Verify local evaluation, build, restore readiness and memory headroom on a fixed revision. *(Done 2026-12-17 on `nixos:develop` eval 2, SHA `8de71bad997e10f08c90d293e037f79fe4d8f599`: `49/49` jobs succeeded, `0` eval errors after raising `evaluator_workers = 2; evaluator_max_memory_size = 4608` (`9 GiB`), `0` drv/output diffs vs Phase 1 baseline, `evaltime = 183s`, `hydra-evaluator` `MemoryPeak = 9.05 GiB` (`MemorySwapPeak = 2.09 GiB`), host `MemAvailable = 9.5 GiB`, `/nix/store = 118 GiB` free (`12.88%`); `hydra-cache-sync` indexed `33,426` valid paths / `303,919` refs / `98` roots (`31 MiB` DB) in `2.07s`; `https://nix-cache.aset.love/` served valid `nix-cache.aset.love-1` signatures for `nixos-yifuwuqi` and `nixos-yitaishi` and `404` for unindexed live host path.)*
- [x] `(User)` Add `yitaishi` as a builder. *(Done 2026-12-17: `/nix/store/03g87m3s5qi86q538flxc2b89czwn8bw-nixos-system-yitaishi-mesa-git-27.05.20261215.0e38b80`, `hydra-builder.service` active; registered in `yifuwuqi` queue runner over Tailscale gRPC `100.69.0.6:24205`, `machinesTotal: 2`, `speedFactor: 360.0` > `yifuwuqi` `240.0`, `maxJobs: 16`, `kvm`, `hasCapacity: true`, `storeFreePercent: 13.52%`.)*
- [x] `(AI)` Verify remote execution and local fallback. Compare against the recorded run, not two permanently active pipelines. *(Done 2026-12-17: live evals 3–4 dispatched `69` build steps remotely to `yitaishi` over Tailscale gRPC (`0` failed, including `vm-test-run-hydra-ci.drv`) and `165` steps to `yifuwuqi` (`0` failed); local-only eval/build verified on eval 2 (`49/49`) and offline fallback/recovery verified in `hydra-ci` VM.)*
- [x] `(User)` Enable the new ingress on `yirukou` alongside Attic. *(Done 2026-12-17: `/nix/store/32fl55qrcwlkc2m7khkdi0jl6sz5khga-nixos-system-yirukou-27.05.20261215.0e38b80`; `https://hydra.aset.love/` -> `302` Authelia, `https://nix-cache.aset.love/nix-cache-info` -> `200` `Priority: 35`.)*
- [x] `(User)` Add the new cache trust on `yixiaoqing` as the canary. *(Owner approved enabling `yi.services.nixCache.client` across all 5 hosts in `modules/nix-settings.nix` and deploying online hosts `yirukou`, `yitaishi`, `yifuwuqi` while `yixiaoqing` is offline — switched 2026-12-17.)*
- [x] `(AI)` Verify signed substitution without Attic, browser authentication, logs and exact-SHA status on the canary run. *(Done 2026-12-17: signed closure verify passed across 780+ recursive paths on `https://nix-cache.aset.love` with only `secrets/keys/nix-cache.pub`, wrong key rejected; Authelia `302` verified on `https://hydra.aset.love/`; exact-SHA Actions status + eval 4 `57/57` verified on `7a3d3a5d8af2`.)*
- [x] `(User)` Roll out cache trust one host at a time, including `yichuang` separately from deploy-rs. Retain old trust for rollback. *(Enabled on all 5 hosts in `modules/nix-settings.nix`; deployed on online `yirukou` `2xi9p8g8...`, `yitaishi` `hnxlivn6...`, `yifuwuqi` `7zwr8whl...`; `yixiaoqing` and `yichuang` offline and will pick up trust on next switch.)*
- [x] `(User)` Pause deployment and drain the Forgejo build queue. *(Idle before cutover, 2026-12-17.)*
- [x] `(User)` Switch build triggers and required statuses to Hydra. Disable the old matrix. *(Done 2026-12-17: `ci.yml` replaced matrix with `audit` + `hydra` (`hydra-bridge trigger` + `wait`); `yifuwuqi` switched with `ciTrigger.enable = true` and `forgejo-runner-yifuwuqi` restarted.)*
- [x] `(AI)` Confirm a real push has the expected audit and build statuses, with one active scheduler. *(Done 2026-12-17 on commit `7a3d3a5d8af2f756a18eca1cd969069ae1d0f42d`: Forgejo Actions `Audit` + `Hydra` passed, Hydra eval 4 recorded `57/57` succeeded, `0` failed, `0` eval errors (`269s`), `hydra-cache-sync` indexed `35,803` valid paths / `335,596` refs / `172` roots (`33 MiB` DB) in `2.3s`.)*
- [x] `(User)` Enable the Hydra CD gate. *(Done 2026-12-17: `DEPLOY_GATE: "hydra"` committed in `.forgejo/workflows/cd.yml`.)*
- [x] `(User)` Run manual CD in `dry` mode for the accepted SHA. *(Done 2026-12-17: `cd.yml` `dry` passed on `yirukou`, `yitaishi`, `yifuwuqi` for `7a3d3a5d8af2` with `DEPLOY_GATE: hydra`.)*
- [x] `(AI)` Verify paths, zero compilation, all five clients and a live GC cycle. *(Done 2026-12-17: `0` `nix-daemon` builds across `yifuwuqi`, `yitaishi`, `yirukou` during dry CD; `hydra-queue-runner` `nrStepsDone` unchanged at `234`; live GC cycle `hydra-update-gc-roots` + `nix-collect-garbage` + `hydra-cache-sync` reclaimed ~9 GiB (`107 -> 116 GiB` free), keeping `326` Hydra + `172` Harmonia GC roots (`0` broken) and all 8 eval 4 `nixos-*`/`deploy-*` closures verified signed on `https://nix-cache.aset.love`; `3/5` online clients live, offline `yixiaoqing`/`yichuang` verified in flake config via `contracts`.)*
- [x] `(User)` Approve phase 5 after the rollback window. *(Owner approved starting Phase 5 cleanup immediately, 2026-12-17.)*
- [x] `(User)` Deploy the checked cleanup one host at a time. Restart the Forgejo runner only when idle (`restartIfChanged = false`). *(Done 2026-12-17: deployed `yirukou` `jqh10kli...`, `yitaishi` `abc5caja...`, `yifuwuqi` `jmj1inj4...`, restarted idle `forgejo-runner-yifuwuqi`, dropped PostgreSQL `atticd` DB/role; verified 0 failed units, `atticd`/`attic-closure-keeper`/`attic-gc` `not-found`, `https://attic.aset.love/` -> `404`, `nix-cache.aset.love` sole private substituter, `machinesTotal: 2`.)*
- [ ] `(AI)` Verify the next push, cache fetch and user-triggered dry run. Move evidence to permanent docs and retire this plan.

**Rollback:** At any failed gate, stop. Before handoff, leave Forgejo and Attic authoritative. After handoff, the user pauses CD and Hydra triggers, restores the known-good workflow, status policy, runner and cache trust, then verifies the legacy build and dry run before resuming deployment. Deleting old credentials or stored data requires separate explicit approval.

## Open questions

None.
