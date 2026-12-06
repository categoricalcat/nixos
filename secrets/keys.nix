# bad faith, are we? c:
let
  keysFolder = "/persist/keys";

  # One block per machine: identities it owns and identities it accepts.
  # let is recursive, so allow-lists can name sibling machines and rootAdmins
  # without rec.
  yifuwuqi = {
    host = {
      ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFg0dxFNC3NV4CrwxgpVbFiALycEquvuP3WzWgaY4/a3 root@nixos";
      age = "age166h46fnvf528q282gyvz43k72dk2rsmpvc63nwrv45r9ceuj7qdqxq0day";
      agePq = "age1pq17p6rgjlrnyt5vhkqtjqmagkx3fzq58849jr7ywen3su63sfx5m93dafhys2wk07kng56665lraevdqxxs8x9gmr3x896w49wxaum6gn9w24gyre3vullk7zv3us42tk2hjkxtx8ky6tncavpv572z3um49p6kcw8qmyek8z34frerc5q0ng6xzu8svwgcp3vtlas7sdvxsytv5pssc3lt4g45pyrcc4tst5hzk7xavgu4s4has4jc7sy8gjxssqjrf4nzj6tysshxmvec6mtw2spf9lz9ffh9pghs5kezwww3nhsz72vqufz3z9m8ry936qjp34ml3sctdfpzlkq4zg4ws93f02v56mfl2uksmeq52yy47ynestumpk7f746c2q9xtkcq85zpsuc24p9qje25acm83tfhrqeqvr8f3s9tympj3jqufgurj04y4wjyxmu0s9tq9d8y8f8x0444f5ghzl3xs4pcx5vd3c2989a8xuy3txwwyv40pcxsem5jjumtr2q6wkg474dezz8j0sswuuk3fq8mgjyvxrl24zptnkpx4u5d9tywsjf5axxpwq23pfp88qzyfzjaztlfsd52lfy3d3qqalzk04gftz0lkexra96afd4djea4nyxv7n5y6nmtrdkrwvhnmu9klfnvkcl52tzxfvxhreyrrxq4z44tj4zyq5ycqaurez453p8ef5hz93pdcfarjqpghtp9hru4gj0yq099scy9d2t3qt2wed8gjvet9k3glx8c8pe2rgs323f3gkfyr8g9qmt5d9su5dfgcr0q4a05z7wwpy95xk9ye0nczwgrq57lz2aggj4fkj99mexz0qy5hqrj5ltxdm7nkdhvec39c6jql3nqgwymep0w0e3fgxhdavwjux9xxql02225dkttay2rtz7y7egv3czjgjvv3ntxampzl0zzthu67n5syvjhkx8fhx6w7navl2427tw9zfn3wem2mqhr3nax5nmkaplsgvrptph4v5r5w8kewgtu4q73zghts2hqk0z4j3apxm5yek8gkpellf5hfzsq5ejqn078s9d4dxteuq8mxpsnf9wpzkzgefj4k6pj4kz3ednezah93x7kcavyvnqfusk75jx0vults4xj967wppf5jrzrwvspa57shfvavzgakky5n5zn243s4sqwusncv45yfmcres68wxvn0pe5ndv2gtmk69msq78kpje4whx98lh224h99uzzku95gvennn200hcudduzearspt69aukvx0nvt6ttyqrzprn0898xruf2cwfv9cl5qthw7tsq3u3p40c9s3jnyny52lcmje85798hltpdpa3qldrjas4uwsnqqyejscu230fvgz0dfv284j53jy9dacpw5q4z8njuy2wjeumkffeg2t6jzh5xsep52sznuslry6j630xv5kxy0l6zy0wssyukfa5h8x9jdy3wsup8duh0xvz7e6p6z69pchyd35nexl54yfsdq9g50xnvdqcy2957nzxnzsj9ywgt3xsc9qep0dyzpssgzax743jvrnffwkvqlk64y8882p975nc5h5cn9npk468vqtt04nsvrmrxj59je35ev88j55x45mqw6ynu69ke7mgzhkd88xknqfp9gvy5wh2kf0a9zr9vy9667v5gu9q0gtq26xd9nz46v72ygruc65yc5k2dg0e5zjxk7tucmrc0fn6rjhswtx6rtsrld7wtauzpq2cwlt8p40se04m6h9ljwkzu7qxyddegzf6sryud0zd9w9q92rnthpm8046tppmwu2zqfx27pcnsrlcvh735rv8eyvcu7lyl9rpf4sldug76zsku0qjcn7cfza9e8xu007e8yyumua40znncxl65xe8t2xtj8l74f2hy2jsz62r0ecr2laguxkrz5qvfvrhru8mvt9u";
    };
    yi.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDeXXVs6DAB79MLlw8ObQvY2j1Ld5ROaicFOurYgMBZX yi@yifuwuqi";
    ai.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIfeDtTmqxtZAJem+P21xb+YSFxUQW1UP2NCVFy10YAJ ai@yifuwuqi";
    allow = {
      root = rootAdmins;
      yi = [
        yitaishi.yi.ssh
        yixiaoqing.yi.ssh
      ];
      ai = aiAgent;
    };
  };

  yitaishi = {
    host = {
      ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAlLwAuRQDI58Jmpzv7G5V8ltbEdtgMErZUTG65ZUFzx root@yitaishi";
      age = "age16wh0k266hst8yffnwgxedksftqme6qjr3rxz453ezrl5yft47uwsfhye9m";
      agePq = "age1pq103426u6xhucstgjv9grzzfnxtk55kgemzg3kz2z0l99sntrj40pzdxcpcxa8w09z9x83qwq56c9cx37cwjqkvqdwdwc5ts38hffz98l3ruxgqhdr655pwlzp204j6ffz3d9c02c7xk3yw9am70fjwakp4sqec9xx6wy9afz5chufx3n9e2n5vlweurrrrtyknnfkfld6w6w3sg32y4l93q3wjh3jdmlmsq6rkssf0qeysk3x974m6syncfcas54qhvh0dj5uls6cmqec5hhrz62erpp2zqfyzkut20yg9qamf0et7pd7k4gpsvg3mvjts045hx7nrs5tfy6z542un5uj2w3pkc6nygvltvvs0ts6lc52qkkmttu5sk68hgndnyyhn3vxrwl7w48plwnsgrxwwt4mx4z39s8njmzvxwlyk7ur0g5rwawvha243p8a6vllnvq379c6ylrxeucsf045tp7ga74mn3y30mnvrrzqrny6pqhkekk8htkxcj4et4svwwqwcyt0gwgcraecdtg9z3m4gqlrg567d3q8gtgy0gpvr4cr0zzg226tr27th3gu9zafvkrg9qwtcagun64qwy9ep0shjgauhxmt2fk68eygmjsncnqqeljcvm4vjdf6swfqm6c3jghupskueng9yq2w5jvyv4ay5adh50e3k9306pahgaaykayzzg8g0a608tnghs7nz69zaxafltu8tv0c0z7urd6ayutnwjqfwzjmg6j292lnks8n7sdqw7usshq4qeg00g3zwjk460qfh3drtc7vqtusj8zshpnydzqrpu49vavshzqfk4z58fvuhp66s7rm3n0jpsw0ss4cxkw9a6q02njrczkyjjdsklqnk982a9skcfcq4zrv9jhp4pcjmql962epazqn0y3ywl2cpt66zgf03dzd5x5545lejz0vzcpduky0jju7tzcy899gqkkxqlqv547edgml6zak3mw6njvwclkeesl2zxre3uk8xpyqeurepvv763pdwecklmjuvfz33mzlxtj4y8p74px8nwdslyux0w49206xw2g7z2qfhyjxxjafz4h4cvxra9v08uase7ns495ytqtvqwgmqz524yzanp9q9x7uyx0crsfrux45uspgh2xxrjxn0f3x2fpvcktlakycezxf7cng5g36sh2nuxqvsuqf3vdphlxn4vl73gg8xrp3kavme6c2f7rmtd8hxvrxw486q3g7ywmyc66vwf2zjdf9mju4vzp60hz3zrxgy8as4xs9rjayx3t5pdxvxweqwug82jmdu62e9urmrqpms6jsdw7jt80kzzdmaczwfrnhy9v6h6t6w4gejqnaudmjaqs92fn6twmmx2e9v4fk00pd4aktcc6ftgs4r0wsy2zfjjad57rx2x3kch7m3zxc5ytd5kt4duy9erqqxmmj3v3dapkm0nq3mszm4xr8xktxsnzw57w9hm9sdf29l9tqh4lnsw82ja5pqajvswu6dpp6gmgcgeh5ydgmwet6urjm0g8qhpmwt83nykxkv2ncm83r9trkp3nzk949c600qtx9q9nhkz8mxd622t63c36a6gfn3rgrexntfekgyezzhfve9jzum7448n3cs5jchrrl8g40lwm6zhnjpl6f2gefq2glcst4mjechwfzuxdrch23k5a6g4z3rkjnfw9ngh34n07k2hq770yna7r2nkjstl2pn77vkyg3gnqy45cthaq8y7kv4r5f8yr7zzwm6vy7h9pe5tu8tt0hzp3daf27vyaccg72emyxkvyqsys96de0tyylzn4kvd2qjggwn26q99z2gsx2uzmvlr4ce9446mw6cndlry8a99flsufde98e8smmv93v0q9q35vavy7emsua9m5hs6dhm7a2f42nxjqdg35t4f59a2yt3euqxcavmr6s";
    };
    yi.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINUpbp6NRYWITCqLUv3vLwbzH+R2wONlUHRSUvQgtQnr";
    ai.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAeFhfoGC6M5MfcnqSPTU0yRnxTHT6MxYUiR2HqjXYRt ai@yitaishi";
    allow = {
      root = rootAdmins;
      yi = [ ];
      ai = aiAgent;
    };
  };

  yirukou = {
    host = {
      ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPcmdHKr8j7x8uIx4qZ6qJTMS47YGsKHv1udKpR8eRbn root@nixos";
      age = "age1netr6u2q9ecz56cslyhka9gqujgdul0zhgrppnnfw0v9wx46f3xqmte9an";
      agePq = "age1pq1ugvjms9kkdkxsvpzk9fpdgjmwsms7wn5qusvxxwmj68ej7sax8yeurrmk3jakmynn23akwjnmraq3qsn3sxl8zpkzf7k6va4yzvymgk53phawxg6efwwwujrwf7xs24zfx850zwsmpmd927xm6zp8jx3qpwwdsc3qfqnrkx2rh39l7n5jgwkj7ds9f9c9kfn0advw6a3ya8ytrwwu89lkvdj47rhrgkxevy72fxuldj80ty8gs23n0e82lm4kd96kxfyu5azldkxrjwf8l4jzjdrav4eac5y63zes2pujctjgutvce83z3e6wuv8kq9kkxsktglm3zsfuezqmzqenc2m4h97vya5u7xq87slffuqp4h6ru69x4vzz9ruy22ms7rcgck6sc0ayez5tqhpre7wtfgu2ev4vpmg560tydacjjdpmys4fgaqtrhtx2pherzqdd5g6wxykmez0dnhk3tcz6f6slyr6uzppa3q07fx29tsxd4xvqsrq8wy4ncgp2fv5tpt3gr0zp6a3lwghwnkvruaqheamw3vvytu8hu4kynqdxsagcjjxpzxq4qk4c7xx4m2kq6md2hzlfg9awcred6z4n7vj9g8prc6lp09u9rv5m5nuts39cfcjt5avpwz22ywrjyk08jz4jltzyy8cfvtta3fzq4udeuqjm88sc4rmdnzawrpqac9rc8enk5tqtx6hfdtvx5054fzq80k522ktym0zwtfqv6nner2jmgcst62d34thy7wucnjxpqp3wprp2lqz6w83s749jtp82sngycxceuewg0d665rgf995kn84jc4zj962c8r9jjsklyzw6z5c3wujl43rxnpwfl2lepzwemk9wps8am78daflxtzzcetnxa3ay0uv7fh4r68xwm8gj2p7yfkww6egfw52mqjqxx5l7zwydrvmk8p5e88qk0dqylgx227d64ja32gjewx5h7shduenejynwe9zz3y9syh3960ypsfx9dkayd9dy5rzj09wmdh4xpgejykclmujdv6xhfr32yvwgclerrd45dptxgctz6jnwj2t0r3jarrayz8supjv5mk83tcwefyvu2xgl22l7tvkfqmpw5u7crf86pdg9pc2t4nsp58p2tk9gcnxqfk2n5e7le5t6e6wzen2ppn9dm90nj4swwqhrcmkza4qyc8m7pvj2xf8pl3wrvqktnqdqzu6t9nrpdzvrgrhu25gfsfrpgqk3x9ln55fq3ksjdwjdfmyrr6a59hl2z5lslqz8aqstkhkqkfcgmf99xg039nyvrv2v6w32nr62mkwsq3etpcrue7znmxkazfk4qzlvmrg2j2wese2aes0d7j4gnnn5q45c28kdn755x4pgj2qy3uzryq6ms6v24qqtclm9ppcqgsecxg6csndcv2s6vlu44025evqvmptm43xj3ngkchtyrayfcuclcnyu74zp0sqycv64jrj7m5z5xyqfneck9xj9j07lp2pjzd7jf89mxsfkd0hws0xxnqra7gf44qkaxsen3rtnzg538acsgtm0fnhpch5609hxn3apeqypss3u3tnajerjh6prdsvhxz6e46e7vhuvnufjlmygpfhqqfk43a2jevj5g6p28r2d4cgckd3znjkyessdn4tc5xsag0lnyezuyl2xajpg5kexd5c3ufsps9lxuxnefh34a2tw4hw3y56puu262n7jmesua64rslhj4jlp7yh2d9pze6j4afv8zuvefccg6ts4w0t3u9fmcfff4mpfwz6chwy3qxw068lsgpdxrq50d5ggnpr6v70r2txmn9vq4rzt8ljxe96f400hh0ugsrkkt42wkd4p8x579vs4702kxhaf445tsmcxeluhw6rr959cwpccvxx0nu2cfc2qkyqj050pekt4n446qu8kgcpw60ty8ftke9";
    };
    yi.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICU0876qeNJLIxk1PPOknm8gWxlbqbuSuy89FPofzh7W yi@yirukou";
    ai.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICKpimnH0veob7IVu4y1EWEmicQFLrMSXf185BOjMzDi ai@yirukou";
    allow = {
      root = rootAdmins;
      yi = [ yifuwuqi.yi.ssh ];
      ai = aiAgent;
    };
  };

  yixiaoqing = {
    host = {
      ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA9kVxqYIW4P8q9jm0DZ4YdZUynbgsUYoMR023HUhMZN root@fuyidong";
      age = "age1u65y7my2zrctutytmhwjdjnrlqvk6x5vs42s4z333wldy9djeywsd63svn";
      agePq = "age1pq18zwxnkq8vdngntmcew0cgv469rcc9tqg8l3pczxspz3e5uq2dmu4ndesnzjt5mgxnstz0jsj92qyaga2wdlmg796dqkc6dpugv6qug02nfh3fpuvl3ykmd3deyk29dx4p2jv0z4qmjj5kyucjqzfa02x9kc9q3n22xma447yz2psragptv77jspuhx9laka3ecu99x4mj5qrvxgdu6xt2xvwfx9yhtwvyq9g28m85skra240zzrg9g38j6u0vhs4nrx86d9k0mdn76jvtclmed6thgclw2sxrx2t85l520qtdy0egs5d2ynllmkgadjcge5fggl47slm7jfwlkzj3lw3p6hep8ys6yr442jdranklfks4esg5krp8q3vyhp88zfz560ncp4xn0hqj2y279eyq8t8r4eh3mr7jl7tywxcqycetmesg244z06xwaywpqyv5nzgjf2gy9vq2tksvv4lxpr2cpea0zwzlet3ctxq5uw0hsqdk2a3g3jjk3n80y799972uuz7puwg7ncu79jgyc9uh3dq9qfdj33x69qevvr8r0v59grllxljyccawrup8wnnna9svjh3cjme6pd92m545rxr0xxvsa4c79w7r4wzcp96p2mkfyh3xg5v4wl4pe5klknvsl7x9k22ww83ccc9pcdqfarzyuxr5sh6j6vrkmqzaud6k6z6tejrp2pudvsslj0r5wwgta4f4973qpla23xd3wvyg5xxquan5yqqkkl4j8ty754xt2ej9umfrflzh8dw88r8s9mahyamtr5xsgtxcc6lc2zxzfymv5qt0fnt6gw9pwxc2taq8dwephp49uen9wjg2qd3nqnps528qgsyj9gm7ss60el04qspt9urq9djfl9grxx3w2k0rgea6f55d9ayqqvjsghgfznxw69svkz7zgmal7vstyu58d5ej8px7e3u5edyvqmnc4zve7x9g6ce8nytyxaaptwqy0ut0aqhyc60gstnu4x85r6kwpt3hvygkcvhqu7h6ca03tymexrfceq0ddaz2pccs3udy06yeqccpsv5yavgrgfec8q0k6jp83suf6nsypx3p357w2m4ler3upuq3y77sv42jq4smk9lq03kwaqxxjepwzytfxlhx8xy7crnv5y8sj3dw9gp7agesgg6y6nj239ncnhe5c74tjllkvql8prvfnnj9k7h9gjpl3jeedg7275f4vqu2awhhs9j035z99mfevgpy67feje33wzcdvwr926mmr2mv9mnwuvskwp58dj94xa7dyanx3nsv734gsakc2jkffechumnnkl9jlrxjgdvtwg4wvkf395pdjcgcpsc03ghy3tvhvnynua2gq0y86ct49jd67ssn6jx30z6fgdz2p4m0jrcs733yex0rdag8cppq7es5v8aj97dnsgchpy4e0ztqt7jk7vsjaa5nzccdykzctj58v0wx8qd0f826hpguddt4rl256hthytdw94u7kw0gks40j3ycmjq53ccsgls09g6jrdtalf5rejqquk3vkdjafdyl3strtcgx46fd0pqz094r9tkms6qu6e9vhwqkngzcyvf0vr0263kadh5ycgf2ck2nqg98yst72gqj85jnk79g4szp36fn4ychtdja7wc4shf0fx3vmyrfjnwmj3svdhvsasz2zmy9v3flp3q3sztd2l8pxr7zsejsdplxx6knv2e8vsf093nwpl5xp6eydrjlpdgpya5rvffgefr7cz03sanqae3tv35gvt7k70r2f3hca6k0ty39qxnwrckff8463jt98p60xzxzq6h2rpgd0nj5p5tg9r40a2axkdds444qhz06yhk56refma0v7hp76kjaezjqqdc0rr5cpxzjdljgsuh0gs3smaa3lnzg3k2fp8kalnkpaqv7ravgpcffgccvpeq";
    };
    yi.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEnmvcucoKU8G0WLIV6NMsen1Es94bC/3yCRwOLEV2mP";
    ai.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMvsQ0jz1OKb1QOm7VfniDauBrCa1WeZNwnXzhIf1dud ai@yixiaoqing";
    allow = {
      root = rootAdmins;
      yi = [ ];
      ai = aiAgent;
    };
  };

  yichuang = {
    # Not a keyed SOPS host. Placeholder until it mints.
    host.agePq = null;
    allow = {
      root = [ ];
      yi = [ ];
      ai = [ ];
    };
  };

  machines = {
    inherit
      yifuwuqi
      yitaishi
      yirukou
      yixiaoqing
      yichuang
      ;
  };

  ci = {
    deployPublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINg1PN5erwfilOhC9MEMSgEf0Mvvnh9+cv/l2oRorDuX nix-builder@yifuwuqi";
  };

  # Clients (yitaishi, yixiaoqing) and core server (yifuwuqi) can admin the gang as root;
  # perimeter gateway (yirukou) cannot SSH into other nodes as root.
  rootAdmins = [
    ci.deployPublicKey
    machines.yifuwuqi.host.ssh
    machines.yitaishi.host.ssh
    machines.yixiaoqing.host.ssh
  ];
  aiAgent = [ machines.yifuwuqi.ai.ssh ];

  keyed = builtins.listToAttrs (
    map
      (name: {
        inherit name;
        value = machines.${name};
      })
      [
        "yifuwuqi"
        "yirukou"
        "yitaishi"
        "yixiaoqing"
      ]
  );

  hosts = builtins.mapAttrs (_: machine: {
    sshPublicKey = machine.host.ssh;
    sshPqPublicKey = machine.host.sshPq or null;
    ageRecipient = machine.host.age;
    agePqRecipient = machine.host.agePq or null;
  }) keyed;

  users = {
    yi.meshKeys = builtins.mapAttrs (_: machine: {
      sshPublicKey = machine.yi.ssh;
    }) keyed;

    # Read-only `ai` account (see docs/src/services/ai-ssh.md).
    ai.meshKeys = builtins.mapAttrs (_: machine: { sshPublicKey = machine.ai.ssh; }) keyed;
  };

  access = builtins.listToAttrs (
    map
      (account: {
        name = account;
        value = builtins.mapAttrs (_: machine: machine.allow.${account}) machines;
      })
      [
        "root"
        "yi"
        "ai"
      ]
  );

  # Classical age, plus minted age1pq1. A null placeholder stays out.
  sopsAgeRecipients = builtins.concatMap (
    machine: [ machine.host.age ] ++ builtins.filter (r: r != null) [ machine.host.agePq or null ]
  ) (builtins.attrValues keyed);

  # One key group: every keyed host's classical age recipient, plus each
  # minted age1pq1. Parameterized so sync-secrets.sh and test.nix render
  # the same shape. null placeholders are filtered before this runs.
  sopsYamlFor = recipients: ''
    creation_rules:
      - path_regex: (/persist/keys/sops|secrets)/.*\.yaml$
        key_groups:
          - age:
    ${builtins.concatStringsSep "\n" (map (k: "        - ${k}") recipients)}
  '';

in
{
  paths = {
    inherit keysFolder;
    sshHostKey = "${keysFolder}/ssh/ssh_host_ed25519_key";
    sshHostPqKey = "${keysFolder}/ssh/ssh_host_mldsa44_ed25519_key";
    sopsDir = "${keysFolder}/sops";
    sopsDefaultFile = "${keysFolder}/sops/secrets.yaml";
    sopsAgePqKey = "${keysFolder}/sops/age-pq.key";
    # AI lane key, relocated out of /home/yi/.ssh (Stage 4d flips ai-ssh.sh to
    # it and walls the dotfiles dir off from agent daemons).
    aiSshKey = "/var/lib/ai-ssh/id_ai_mldsa44_ed25519";
    # Runtime path where SOPS installs the CI deploy key (forgejo-runner, 4d).
    ciDeployKey = "/var/lib/nix-builder/.ssh/id_deploy";
    userGitSshKey = homeDir: "${homeDir}/.ssh/id_git_ed25519";
    gitSigningKey = homeDir: "${homeDir}/.ssh/id_git_ed25519.pub";
  };

  inherit
    hosts
    users
    ci
    access
    sopsAgeRecipients
    sopsYamlFor
    ;

  sopsYaml = sopsYamlFor sopsAgeRecipients;
}
