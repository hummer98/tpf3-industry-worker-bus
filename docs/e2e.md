# 自動ゲーム内テスト（e2e）と読む口の命令

開発用の注記。プレイヤー向けではない。

remote_probe（hummer_remote_probe）の拡張として、`content/remote_probe_ext.lua` が命令を持つ（remote_probe が `hummer_industry_worker_bus::/remote_probe_ext.lua` として読む）。remote_probe が入っていなければ、このファイルはだれにも読まれない。

```
python3 tf3ctl.py --owner <name> mod hummer_industry_worker_bus                                  # 命令の一覧
python3 tf3ctl.py --owner <name> mod hummer_industry_worker_bus state '{"industry": 15769}' --read-only
python3 tf3ctl.py --owner <name> mod hummer_industry_worker_bus state '{"group": 15782}' --read-only
python3 tf3ctl.py --owner <name> window --entity 15770     # 産業の乗り場の station で、産業ウィンドウを停留所タブで開く（下の「停留所タブの開き方」）
python3 tf3ctl.py --owner <name> mod hummer_industry_worker_bus open '{"industry": 15769}'
python3 tf3ctl.py --owner <name> mod hummer_industry_worker_bus choose '{"count": 3}'
python3 tf3ctl.py --owner <name> mod hummer_industry_worker_bus press '{"button": "create"}'
```

## しくみ

- remote_probe は拡張の命令を GUI スクリプトの Lua の状態で走らせる。ダイアログは react の Lua の状態にあり、そこからは届かない。
- `state` は、ダイアログが開くときと同じ判定（`pick.lua`、純粋な Lua）を、その場でゲームを読んで回す（`game_read.lua`）。**ダイアログを開いていなくても、ゲームを変える命令を先に送らなくても読める**。遊んでいるゲームでも `--read-only` で使える。
- ダイアログだけが知っている値（`dialog`・`dialogs`・`view`・`lastResult`）は、ダイアログの側が GUI save data の `hummer_industry_worker_bus.e2e.rep` に書いたものを返す。ダイアログの側が書くのは、開く・選ぶ・押す・答えが返る・閉じる、のときだけ（毎フレームは書かない）。
- `open`・`choose`・`press`・`close` は、依頼を `hummer_industry_worker_bus.e2e.req` に書き、ダイアログの側（`bridge.lua`）が 0.25 秒ごとに読んで、**ボタンと同じ関数**（`dialog.lua` → `session.lua`）で実行する。依頼を読むのは、通勤バスのセクションが出ている停留所タブ（産業ウィンドウのタブ）か、ダイアログが開いている間だけ。産業ウィンドウが産業タブのままだと、セクションは描かれず依頼を読まない。5 秒以内にだれも取らなければ、依頼を取り下げてエラーにする（先に `tf3ctl window --entity <産業の乗り場の station>` で停留所タブを開く）。
- ロードの直後、ダイアログの側が最初に依頼を読むまでは、セーブに残った前の `dialog` が返ることがある（最初の読みで `open: false` に書き直す）。その最初の読みで、セーブに報告が残っている依頼は済んだものとして扱い、もう一度は実行しない。
- 答えを待っている間にダイアログを閉じて同じ産業で開き直しても、その産業のボタンは答えが返るまで `busy` のまま。結果は開き直したダイアログに出る。
- `lastResult` は、最後に答えが返った押し（作る・追加・置き換え）の結果で、ダイアログを閉じたあとも残る（`session.lua` のモジュールの変数。ゲームの Lua の状態が作り直されるまで）。どの産業のものかは `lastResult.industry` で見る。

## セクションの場所と、停留所タブの開き方

- セクション「通勤バス」は、産業ウィンドウの**停留所タブ**に出る（`content/gui/iwb_stop_card.res.lua`、`::StationGroupEowExtensionPoint`、order 40 = IPD の 50・AAT の 90 より上）。停留所タブの中身はバニラの駅ウィンドウと同じ StationGroupWindowContent で、町の停留所の駅ウィンドウにも同じ拡張点が出る。セクションは、その駅グループが産業の乗り場（`pick.industryStop` が返す駅グループ）のときだけ描く。判定は `pick.stopButton`（駅グループ → `STATION_GROUP.stations` → `getConstructionEntityForStation` → construction の subconstructions のうち INDUSTRY を持つもの → その産業の乗り場がこの駅グループか → `pick.button` の条件）。他社の停留所（`ownershipState` が `Foreign`）では condition で出さない。
- 停留所タブを開くには、**産業の乗り場の station**（駅グループではない）の entity で `tf3ctl window --entity <station>` を送る【ソース、未計測】。読み筋: remote_probe の `window` は `react.fireEvent(nil, "selectEntity", {entity, stack = false})` を送る → `view_manager_util.wouldCreateView` は SUBCONSTRUCTION を持つ entity に `(産業, …, true, station)` を返す（view_manager_util.tl 262〜269。産業の construction からは INDUSTRY の subconstruction が選ばれる、同 160〜163）→ `replacedEntity = station` が `ConstructionWindow` の `initialSubconstruction` になり、そのタブで開く（make_entity_window.tl 415〜442・184〜198）。産業ウィンドウがもう開いているときは、`openEntityEntry` の `replacedEntity` でタブが替わる（make_entity_window.tl 217〜220）。station が SUBCONSTRUCTION を持つかは、ゲームで見ていない。
- station が SUBCONSTRUCTION を持たなかったときは、`wouldCreateView` が駅グループを返し（view_manager_util.tl 276〜278）、産業ウィンドウでなく単独の駅ウィンドウが開く、と読める【ソース、未計測】。その駅ウィンドウにもセクションは出る（同じ StationGroupWindowContent）ので、判定と `open` の受け口の確認には使える。ただし frame は「産業ウィンドウの停留所タブ」の絵にならない（ウィンドウの題とタブの有無で見分ける）。
- 駅グループの entity で `selectEntity` を送ると、`wouldCreateView` が駅グループの最初の station の construction を返し（view_manager_util.tl 199〜214）、産業ウィンドウが**産業タブ**で開く【ソース】。駅ウィンドウは開かないので、こちらは停留所タブの代わりにならない。
- 開けなかったら、`state '{"group": G}'` の `stopSection` で判定だけを読み、絵は人が手で開いて見る（タブはクリックが要り、tf3ctl はクリックを送らない）。

## 「路線を作る」のあと

- 路線ができて、頼んだ台数を全部買えたとき（`lastResult` の `action` が `create`・`why` が無し・`line` がある・`bought` = `wanted`）だけ、ダイアログを閉じ（`close()`、印も消える）、続けて作った路線の路線ウィンドウを `react.fireEvent(nil, "selectEntity", {entity = line, stack = true})` で開く（バニラの路線管理の「路線ウィンドウを開く」と同じ、manager_window.tl 2270〜2281）。`stack = true` なので産業ウィンドウは残る。
- 失敗（`nodepot`・`refused`・`notime`・`noterminal`・`linecreate`）と、買えた台数が足りないときは、ダイアログを残して理由を出す（今までどおり）。
- 車庫が遠くて止まったとき（`fardepot`。下の「遠い車庫」）も、ダイアログを残す。失敗ではないので、ログの行は出ない。
- 閉じて開くところはコマンドの答えの callback の中で走る。そこから送った `selectEntity` で路線ウィンドウが開くかは記録が無い【推測】ので、e2e で見る: `lastResult.closed`（閉じたら true）、`lastResult.lineWindow`（`sent`: fireEvent がエラーなく返ったか・`line`・`why`: エラーの文）。`sent: true` でも開いたとは限らない。開いたかは frame で見る。閉じる（`removeAllWindows`・確認のダイアログ・`removeZone`）も同じ callback の中で走る（これまで callback でしていたのは作り直しと bridge の書き込みだけ）ので、ダイアログが消えたかも frame で見る。どちらかが効かなければ、次の手は、閉じると開くをまとめて 1 つの `react.enqueueJoin` に入れる形。
- 答えが返る前にダイアログを閉じていたときは、閉じも開きもしない（`lastResult.closed` は無し）。ただし、閉じたあと同じ産業のダイアログを開き直していたら、結果はその開き直したダイアログに入り（上の「しくみ」）、そのダイアログを閉じて路線ウィンドウを開く。別の産業のダイアログが開いていれば、そのダイアログはそのまま。

## 遠い車庫

- 判定は `pick.depotCheck`: ゲームが選んだ車庫（`findBestDepotForLine`）と、路線の停車のうちいちばん近いものとの直線の距離が 2,000 m 以上（`pick.DEPOT_FAR`、仮の値）。車庫の位置は建物（construction）の箱の中心、停車の位置は station の最初の利用圏の中心（産業の乗り場には利用圏が無いことがあるので、そのときは station の箱の中心、それも無ければ建物の transf）。
- 車庫か停車の位置が読めなければ、遠いとは言わずに買い、ログに 1 行（`[IWB] how far depot … was not read`）。読めない停車が 1 つでもあって残りの停車から遠いときも同じ（読めない停車が近いかもしれないため）。`state` の `errors[]` にも出る。
- 買う直前に 1 回だけ判定し、頼んだ台数の全部をその車庫で買う。遠くて、「バスを追加」を押したときにその車庫の注意が出ていなければ、買わずに `why = "fardepot"` で止まる。「路線を作る」では、遠ければいつも止まる。
- 注意の下のボタン「車庫を見る」は `press '{"button":"showdepot"}'` でも押せる。カメラの x・y だけを動かし、送った値と読み返しを `view.depot` に残す。車庫がもう無ければ（`why` が `gone`）動かさず、判定し直し、結果の行が遠い車庫の文なら消す（`lastResult` は残る）。

## ダイアログの大きさ（layout）

- ダイアログの幅は、中身に合わせて 440〜600 UI px（`iwb.css.lua` の `Window!iwb-window` の minSize・maxSize）。右の端で置く（anchorPoint {1, 0.5}）ので、広がるのは左だけ。バスの ComboBox は最大 484 UI px（600 − padding 8×2 − 見出し 90 − 間 10）で、それより長い車両名は ComboBox の中で切れる。題は「通勤バス」だけで、産業の名前は本文の 1 行目（`IWB_INDUSTRY`）。
- 1 行だけの文（産業・停留所・路線・型・いちばん古いバス・注意・結果・エラー）は class `iwb-wrap` で、幅の上限が 584 UI px（600 − padding 8×2、sizes.lua の `TEXT_MAX`）。それより長ければ折り返す。見出しと部品が並ぶ行・ComboBox の項目・ボタンの文には付けない。`layout` は文の幅を測らないので、折り返しは frame で見る（文の終わりの「。」まで見えるか）。
- `state` の `layout` は、ダイアログの側が測った値。測るのは、依頼を読む 0.25 秒ごとの poll（停留所タブのセクションか、ダイアログが出ている間）で、大きさ（幅・高さ・`visible.w`・`scale`）・`busInside`・文が前と違ったときだけ GUI save data に書く（開いて落ち着くまでの数回。位置は比べないので、ダイアログを動かしても書かない。書いた値の位置は、その時点のもの）。閉じると消える。ゲームを変える命令を先に送らなくても、`state … --read-only` で読める。
- 欄: `unit`（`fraction` = 読んだ四角の値が画面の割合だったので viewport を掛けた・`px` = そのまま・`none`。読めた四角だけで決める）、`viewport`（`api.gui.camera.getSize`、画面 px）、`window`（`builtin.Window` そのものに `react.ref` で付けた node ref の `getPosition(0,0)`・`(1,1)` から。`x0`・`y0`・`x1`・`y1`・`w`・`h`、画面 px。margin を含む。下）、`content`（本文のレシピ（IwbDialogBody）の `useSelfRef`、ウィンドウの中身の BoxLayout。`window` と同じ形。記録だけで、判定には使わない。下）、`bus`（ComboBox の node ref から、同じ形）、`scale`（UI 倍率 = 画面 px ÷ UI px。`(content.x0 − window.x0) ÷ (左の margin + padding)`。数は sizes.lua（iwb.css.lua と同じ定数）。`window` か `content` が無い、または 0.5〜4 の外なら無し）、`visible`（見えるダイアログの左右: `x0` = `window.x0` + 左の margin × `scale`、`x1` = `window.x1` − 右の margin（495 UI px）× `scale`、`w`。画面 px）、`busInside`（ComboBox の右の端 `bus.x1` が、`visible.x1` − padding（8 UI px × `scale`）から 1 px 以内か。`visible`（= `window` と `scale`）か `bus` が無ければ、欄ごと無し = 決めない）、`insideOf`（`busInside` を決めた四角。いまは `visible` だけ）、`busOver`（はみ出した画面 px、収まっていれば 0。`busInside` と同じ条件で無し）、`windowSizeRaw`（`api.gui.byId.getSize("iwb-dialog")` の `x`・`y` を、ゲームが返したまま。換算せず、判定にも使わない。下）、`title`（題の文）、`industryLine`（本文の 1 行目の文）、`missing[]`（読めなかったもの: `window`・`content`・`bus`・`viewport`・`scale`・`visible`（`scale` は読めたが、`window` が margin より狭い）。`window` か `content` が無いときは `scale` も出る。幅か高さが 0 以下の四角も、読めなかったものとしてここに出す）、`zero[]`（読めたが幅か高さが 0 以下だった四角。`missing` にも出る）。
- UI px にするには、画面 px を UI 倍率で割る（5120×2160 の画面では 2【計測】）。
- `window` は、`builtin.Window` そのものに付けた node ref（`builtin.Window(react.ref(r), …)`）で読む。wrapper のレシピ（IwbDialog）の `useSelfRef` では、ゲームが四隅とも 0 を返し、0 の四角で `busInside` が false になっていた【計測】ため。渡した部品そのものの node ref を作る形は、ComboBox と同じ（react.lua 303〜339【ソース】）。
- ゲームで読んだ 4 つの場合（ja・en × 字 SMALL・LARGE）【計測】で、`window` は margin を含む四角だった（`x0` = 見える左の端、`x1` = 画面の右の端 = 見える右の端 + 約 990 画面 px = 右の margin 495 UI px）。`content`（バニラが entity ウィンドウの中身を読むのと同じ形。content_card.tl 183〜188、construction.tl 3976【ソース】）は、中身でいちばん広い子の幅で、Window が minSize 440 で広がった分を含まない（SMALL では 390 UI px）。SMALL ではバスの行がいちばん広く、`content.x1` = `bus.x1` で、`content` との比べは定義から「内側」になり、はみ出しを見分けられない。そのため、`visible`（`window` から margin を引いた四角）の内側と比べる。
- その 4 場合の値では、`scale` 2・`visible.x1` 4130（frame で読んだ右の端は 4128）・8 回とも `busInside` true になる（単体テスト）。`content.x0 − window.x0` は 4 場合とも 16 画面 px で、`scale` はそこから読む（BHP が UI 倍率を「測った長さ ÷ CSS の UI px」で読むのと同じ形）。
- ダイアログを動かしたときも margin が四角に入ったままかは、記録が無い【推測: 入ったまま】。入らなくなるなら `visible.x1` が約 990 画面 px 左にずれ、必ず「はみ出し」と出るので、動かしたあとの `busInside` は使わない（e2e は動かさない）。`scale` は padding（8 UI px）という短い長さから読むので、1 画面 px の読み違いで `visible.x1` は約 62 画面 px 動く。計測したのは UI 倍率 2 だけで、ほかの倍率で `busInside` を合否に使うときは、frame のダイアログの右の端と `visible.x1` を並べて見る。
- `windowSizeRaw` を換算しないのは、割合とみなして viewport を掛けると、4 つの場合すべてで、frame で読んだダイアログの幅に約 996 画面 px を足した値になったため【計測】。右の margin 495 UI px（990 画面 px）を含む割合と読むと合う【推測】が、確定していない。
- 測るのは**閉じた** ComboBox の四角だけ。開いた項目の一覧（ポップアップ）の幅は、ComboBox の maxSize に従うかも含めて記録が無く【推測】、`layout` では見ない（tf3ctl はクリックを送らないので、一覧は e2e で開けない）。
- 読み方の例（「最初に読むもの」の 9）: 長い名前のバスを選んだダイアログで、`layout.busInside` が true（`insideOf` が `visible`）、frame のダイアログの幅が 440 以上 600 以下、`layout.title` が「通勤バス」/「Worker bus」。

## 命令の一覧

| 命令 | 引数 | 札 | すること |
|---|---|---|---|
| `state` | `industry` か `group` のどちらか | reads | 産業のダイアログが決めること（下の欄）。`group` なら、その駅グループの停留所タブの判定（`stopSection`）も。ダイアログは要らない |
| `saved` | なし | reads | セーブの記録（産業 → この MOD が作った路線）。`lines` の鍵は産業の id の文字列 |
| `errors` | なし | reads | ダイアログの側が捕まえたエラー（新しい 10 件） |
| `result` | `seq`（必須） | reads | 前の命令の報告を seq で読む（答えが `queued` だったとき） |
| `open` | `industry`（必須） | changes | セクションのボタンと同じ。開いているダイアログは閉じて開き直す（停留所タブを開いておく） |
| `choose` | `model`・`count`（1〜4）のどちらか・両方 | changes | ComboBox と Segmented Control。`model` は `busChoice.list` にある model id |
| `press` | `button`: `create`・`add`・`replace`・`showdepot` | changes | ボタンを押す。`replace` は確認のダイアログを出し、その「置き換え」まで押す（確認のダイアログはそこで閉じる。答えの `confirm` に確認の本文・台数・型）。押せないとき `sent: false` と `why`。`create`・`add` は送ったところで `sent: true` を返し、結果は `state` の `lastResult` で見る。`showdepot` は、遠い車庫の注意の下の「車庫を見る」（作業中も押せる。`sent: false` の `why`: `nobutton` = 注意が出ていない・`gone` = 車庫がもう無い・`noplace` = 位置が読めない・`camera` = カメラが断った） |
| `close` | なし | changes | ダイアログの × と同じ |

## state の欄

- 引数は `industry` か `group`（駅グループ）のどちらか 1 つ。両方・どちらも無しはエラー。
- `stopSection`（`group` で聞いたときだけ）: `group`・`shown`（その駅グループの停留所タブにセクションが出るか。セクションの join と同じ `pick.stopButton`）・`why`（`editor`・`nogroup` = 駅グループの station が読めない・`nocon` = どの station も construction に属さない（町の道路の停留所）・`noindustry` = construction に産業が無い（町のバスの駅）・`otherstop` = 産業はあるが、その産業の乗り場は別の駅グループ・ほかは `button.why` と同じ）・`industry`（見つかった産業）。産業が見つからなければ、ほかの欄は `dialog`・`dialogs`・`lastResult` だけを返す。見つかれば、その産業を `industry` で聞いたときと同じ欄も返す。`ownershipState` は condition で見るので、ここには出ない。
- `button`: `shown`、`why`（`editor`・`nobus`・`noworkplace`）。`noworkplace` は PERSON_CAPACITY が無いか capacity 0（バニラの `addWorkplaces` と同じ）。地図エディタは `api.gui.game.isMapEditor()` で見分ける（`state` もセクションの join も。`why` は `editor`）。
- `industryStop`: `group`（駅グループ）、`stations[]`（その駅グループの station の entity。停留所タブを `window --entity` で開くのに使う）、`terminals[]`（`station`・`terminal` は 0 起点、`passengers`、`modes` = TransportMode の値）。
- `mode`: `new`（路線が無い）・`existing`（通勤バスの路線がもうある）・`nostop`（住人のいるバス停が無い）。`button.shown` が false なら無い。
- `homeStop`: `group`・`name`・`residents`・`road`（バスの道のり、m。停留所 → 産業の乗り場の経路の長さ、読めなければ帰りの長さ、どちらも読めなければ無し）・`dist`（産業の中心からの直線、m）・`straight`（産業の乗り場からの直線、m。乗り場の位置が読めなければ産業の中心から。1 m 未満は 1）・`town`（町の entity。路線があるときは無い）・`score`（下の `candidates[]` と同じ。路線があるときは無い）・`path`（`ok`・`unknown`。路線があるときは `line`）・`pos`（`x`・`y`・`z`）・`fromLine`（路線の停留所を出したとき true）・`arrives`（`there`・`back`。経路の最後の edge の端に、行き先の node があったか: `true`＝あった、`false`＝端は読めたが無かった、無し＝読めない（edge の端の node が 1 つも読めないときも）・経路が無い。`there`・`back` が両方とも無しなら `arrives` そのものが無い。`false` も今は `unknown` 扱い）。
- `candidates[]`: 経路を 1 か所ずつ調べた候補（調べた順。町を決める間は、下の「まとめた探索」で着いた順）→ 残り（`straight` の近い順、位置の読めないものは最後に住人の多い順）。`group`・`town`・`name`・`dist`・`straight`・`road`（調べて読めたものだけ。行き帰りのどちらかの道が無いものは無し）・`residents`（全部の候補にある）・`score`（選ばれた町の、`road` の読めた候補だけ。`residents` ÷ `road`²。1 m 未満は 1 m として割る）・`excluded`（`noresidents` = 住人 0・`noroad` = 行きか帰りの道が無い（まとめた探索で、産業からどこへも道が無いと分かったものも。その候補は 1 か所ずつは調べていない）・`far` = 直線の距離だけで勝てないと分かり、調べなかった（選ばれた町の候補は、`residents` と直線の距離で `score` が勝てないと分かったもの）・`notchecked` = 調べる数の上限か、位置が読めないので、調べなかった。選ばれたものと、調べて負けたものは無し。負けたものは、帰りの道を調べていないことがある）。
- 選び方は 2 段: (1) 町 = `road` のいちばん短い候補の町、(2) その町の候補で `score` のいちばん大きいもの。`road` の読めた候補が 1 つも無ければ、`straight` のいちばん近い候補の町で、`residents` ÷ `straight`² のいちばん大きいもの（`road`・`score` は無し、`errors` に `no road's length read`）。
- まとめた探索（選び方の 1 段目）: 産業の乗り場から、住人のいる候補のうち、まだ調べていなくて、`straight` − 100 m（乗り場の位置が読めなければ − 300 m）がいまの最短の `road` より長くなく、いまの最短の停留所と同じ町でないもの全部へ、1 回で探す（`read.findPathToAny`）。着いた停留所を調べ、残りへまた探す。これを、残りが無くなるまで繰り返す。
  - 位置（`straight`）の読めない停留所は、読める候補が 1 つでもあれば、まとめた探索に入れない。位置の読める候補に道のつながるものが無いときだけ、住人の多い順に 1 か所ずつ調べる。
  - 道が無ければ、そのとき探した候補の全部が `noroad` で、1 か所ずつは調べない（乗り場の node が読めず、探せなかった候補だけは残る。node は `api.type.NodeId.new` の写しで持ち、写せないものも読めなかった扱い。1 つでもあれば `[IWB] a terminal's node is not read` の行が 1 回出る）。道のつながらない産業では `checked` が 0 になる。町の側から 1 か所ずつ探すと、停留所の数だけ町の道を調べ尽くすため。
  - 着く停留所が近い所でなくてもよい。勝てる見込みがあって道のつながる候補が残っている間は、必ずそのどれかに着くので、着く順は選ばれる停留所を変えない（上限に当たったときを除く）。
  - 答えや着いた停留所が読めないときは、残りを直線の近い順に 1 か所ずつ調べる（上限は、それまでの分と合わせて数える）。ここでも、いまの最短と同じ町の停留所は飛ばす。
  - 同じ町の停留所を外すのは、町を決めるだけなら答えが変わらないため。外した停留所は、2 段目（その町の停留所を選ぶ）で調べる。最短が別の町に移ったら、また対象に戻る。
- `checked`: 経路を 1 か所ずつ調べた候補の数（まとめた探索は数えない）。`capped`: 上限（`pick.MAX_PATH_CHECKS`。町を決めるのに 20 か所、その町の停留所を決めるのにさらに 20 か所）で打ち切ったら true。町を決める間は、まとめた探索で道が無いと分かった候補は、いくつあっても上限に数えない。見つからないまま打ち切ったときは、道が無いとは言えないので `IWB_NO_ROAD` は出さず、`noroad` でない候補（調べていないものも）から、直線の距離で選ぶ（`homeStop.path` は、調べていない停留所なら `unknown`。`errors` に `no road's length read`）。どちらも、路線があるときは無い（候補を探さない）。
- `busChoice`: `model`・`step`（1・2・3、売っていなければ 0）・`from`（1・2 は元の車両の entity、3 は騒音の値）・`skipped[]`（`step`・`why` = `none`・`notonsale`）・`list[]`（`model`・`name`・`capacity`・`noise`・`from`）。
- `existingLine`: `line`・`name`・`all[]`・`models[]`（`model`・`name`・`n`）・`oldest`（`age`・`purchaseTime`・`vehicle`。読めないとき・バス 0 台は無し）・`saved`・`depot`（`depotFor` の答え、無ければ無し）・`farDepot`（遠いときだけ。`depot`・`m` = いちばん近い停車までの直線、m・`name`、読めなければ無し）・`buses`（バスの台数）。
- `buttons`: `create`・`add`・`replace` ごとに `shown`・`enabled`・`why`（`busy`・`nobus`・`nothing`・`nostop`・`hidden`）。ダイアログがその産業で開いていて答えを待っているときは `busy`。
- `notes[]`: 出る注意の行のキー（`IWB_NO_HOMESTOP`・`IWB_NO_ROAD`（調べて道でつながらなかった停留所が 1 つなら `IWB_NO_ROAD_ONE`）・`IWB_NODEPOT`・`IWB_FARDEPOT`（車庫の名前が読めなければ `IWB_FARDEPOT_NONAME`。`IWB_NODEPOT` とは同時に出ない）・`IWB_NO_BUS_MODEL`）。
- `errors[]`: 読めなかったもの（`LandUseType.RESIDENTIAL not read`・`residents not read`・`the industry's position not read`・`the industry's stop has no place`・`no road's length read`・`age of vehicle … not read`・`how far depot … is not read` など）。
- `ms`: 判定にかかった時間（`api.type.Clock` を 1 つ作り、その読みの差）。300 ms を超えたら `[IWB]` の行を 1 回ログに出す。
- `saved`: その産業の記録の路線（いまも路線のときだけ）。
- ダイアログの側から: `dialog`（`open`・`industry`・`mode`・`model`・`count`・`busy`・`confirm`（`text`・`n`・`model`）・`stopGroup`・`stopName`・`residents`・`road`（画面の距離。読めなければ画面は `dist`）・`dist`・`busStep`・`line`・`notes[]`・`result`（結果の行のキー））、`dialogs`（開いている数、0 か 1）、`view`（`camera`: `sent`・`read`・`error`、`mark`: `how`（`zone` = setZoneCircle の円、`points` = debug.draw の点の輪。`dialog.lua` の `MARK.how` で切り替える。初めは `zone`）・`drawn`・`center`（x・y）・`radius`（円・輪の半径 m）・`key`（zone のとき。`hummer_iwb_mark`）・`layer`・`points`（points のとき。層と描いた点の数）・`why`、`depot`: 「車庫を見る」で最後に送ったもの（`depot`・`sent`・`read`・`error`。押していなければ無し）、`cameraNow`: いま読んだカメラの x・y）、`lastResult`（`action`・`industry`・`line`・`bought`・`wanted`・`replaced`・`refused`・`why`・`error`・`farDepot`（`why` が `fardepot` のとき。形は `existingLine.farDepot` と同じ）・`vehicles[]`・`model`、作ったあとに閉じたとき `closed`・`lineWindow`（`sent`・`line`・`why`）。ダイアログを閉じたあとも残る）、`layout`（ダイアログが開いている間だけ。下の「ダイアログの大きさ（layout）」）。

## 最初に読むもの（ゲームが要る）

試験用の地図で（番号は例: 粘土採掘場 15769 → station 15770 → 駅グループ 15782）、eval（読むだけ）か `state` で:

1. `state '{"industry":15769}'` の `industryStop.group` が 15782 か（construction の `stations` からたどれたか）。`button.why` が `nobus` なら、たどれていない。
2. `homeStop.path` が `ok` か（`findPathNodeToNode` が産業の乗り場の node で答えたか）。`unknown` なら答えが読めていない。あわせて `homeStop.arrives` を読む。`false` が出たら、最後の edge の端と行き先の node の関係を見て、`false` を `noroad` にするかを決める（今は「経路が無い」「空の経路」だけが `noroad`）。
3. `errors[]` に `the industry's position not read` が無いか（産業の BOUNDING_VOLUME か construction の transf が読めたか）。
4. 印: `open` のあと `state` の `view.mark`（`how`・`drawn`・`key`・`center`・`radius`・`why`）を読み、4 秒待って frame を 2 回撮り、2 枚目の画面の中央に、停留所を囲む半透明の青い円（`how` が `zone`。`api.gui.mission.setZoneCircle`、半径はカメラの距離の 4 %、25〜200 m）が見えるか。ダイアログは画面の中央でなく、産業ウィンドウのすぐ左（右端から 495 UI px 空けて、縦は中央）に出て、印に重ならないか。`close` のあとの frame で円が消えるか（`removeZone`）。保存して読み直したあと、円が残らないか。円が見えなければ、`dialog.lua` の `MARK.how` を `points`（`mark.lua` の点の輪、層 1）に替えて同じことを見る。
5. 作成のあと、バスを買えなかったとき（車庫の無い地図で `press create`）: `state` の `mode` が `existing`、`existingLine.saved` が true、`buttons.create.shown` が false（同じ産業で 2 本目を作れない）。作った直後の路線が `getLinesForStationGroup` にまだ出ていなくても、記録の路線の停車に産業の乗り場があれば `existing` になる作り。
6. 重さ: 町と停留所の多い大きな地図で `state` の `ms` を読む（全部の候補の住人を数える分と、経路探索の分）。道のつながらない産業（位置の読めない停留所などが無ければ `checked` 0、候補の全部が `noroad` か `noresidents`）と、つながった産業の両方で読む。`checked` と `capped` もあわせて読む。上限（`pick.MAX_PATH_CHECKS`）は、この値を見て決める。
7. 停留所タブ: `window --entity <産業の乗り場の station>` のあと frame を撮り、産業ウィンドウが停留所タブで開き、タブの中の通知の下・待合室とターミナルの一覧の上（IPD・AAT のカードより上）に「通勤バス」のセクションとボタンが出るか。産業タブにはセクションが無いか（`window --entity <産業>` の frame）。町の停留所の駅ウィンドウ（`window --entity <町の停留所の station>`）に出ないか。読む値: `state '{"group": <産業の駅グループ>}'` の `stopSection.shown` が true・`industry` が産業、`state '{"group": <町の停留所の駅グループ>}'` の `stopSection.shown` が false。
8. 作成のあと: 車庫のある地図で `open` → `press create`（台数 1）→ 2 秒おいて `state` の `dialog.open` が false・`dialogs` が 0・`lastResult` の `line`・`bought` = `wanted`・`closed` が true・`lineWindow.sent`。frame で、IWB のダイアログが消え、作った路線の路線ウィンドウが開き、産業ウィンドウも残っているか。路線ウィンドウが出なければ、callback の中からの `selectEntity` が効いていない（次の手は join に回してから送る形）。車庫の無い地図（または台数 4 で一部が断られる）では、ダイアログが残り、理由の行が出て、路線ウィンドウは開かないか。
9. ダイアログの幅: 長い名前のバス（例「ザウアー・トゥッシャー（10人）」）が売られているセーブで、`open` → `choose '{"model": <長い名前の model>}'` → 1 秒おいて `state … --read-only` の `layout` を読む。合格: `busInside` が true・`insideOf` が `visible`（`missing` に `window`・`content`・`bus`・`scale` のどれかが出ていたら、判定できない。不合格ではなく、読む口の不具合として扱う）、ウィンドウの幅は frame で読み、440〜600 UI px（`visible.w` ÷ `scale` が frame の幅と ±3 UI px で合うかも見る。`content.w` と `window.w` は記録する）、`title` が「通勤バス」（en は「Worker bus」）、`industryLine` が「産業: <産業の名前>」。短い名前のバスに `choose` し直して、幅が 440 に戻るか（戻らなくても不合格にはしない。記録する）。frame で、ComboBox がダイアログの右の端を越えていないか・ダイアログが産業ウィンドウに重なっていないか・題が切れていないか。ja と en、字の大（`--lang`、字の大きさの設定）で 1 回ずつ。iwb.css.lua は sizes.lua を require して大きさの規則を作る（スタイルシートの状態で require が通る記録は無い）。frame でダイアログの幅が 440〜600、長い名前のバスで ComboBox が 600 − 8×2 − 90 − 10 = 492 UI px で止まっていれば通っている。stdout に `[IWB] iwb.css.lua: sizes.lua not read` が出ていたら不具合。開いた一覧のはみ出しは、この e2e の外（人が手で一覧を開いて見る）。ComboBox の maxSize が効かず `busInside` が false なら、ComboBox の中の字（項目の TextView）にも maxSize を付ける形を次に試す。
10. 遠い車庫: 産業の近くに車庫が無く、2 km 以上離れた所につながった車庫が 1 つある地図で、`open` → `press create`（台数 1）→ `state`。合格: `lastResult` の `why` が `fardepot`・`bought` が 0・`line` がある・`farDepot` の `depot`・`m`・`name`、`existingLine.farDepot` が同じ値、`dialog.open` が true、`dialog.notes` に `IWB_FARDEPOT`、`dialog.result` が `IWB_WHY_FARDEPOT`。`press showdepot` → `view.depot.sent` と `cameraNow` の差が 1 m 以内で、ダイアログが開いたまま。`press add` → `bought` が 1 で、路線は 1 本のまま。frame で、注意と結果の文が折り返して切れず、「車庫を見る」が注意のすぐ下にあるか（ja と en、字の小と大）。stdout に ERROR と `[IWB] create for industry` の行が無いか。
