# Auto Commuter Bus Line to Industry

A Transport Fever 3 mod. **One button runs a commuter bus from town to an industry.** In the industry window's Road Station tab, the "Worker bus" section opens a small dialog that makes a bus line from a bus stop with many residents, in the town nearest by road, to the industry's own stop, and buys the buses.

Workers raise an industry's production, but they come only by passenger line, so an industry gets no workers until a line serves it. Doing that by hand means finding a stop with people around it, making a two-stop line and buying the buses, for every industry. This mod does it in one go.

- The stop: first the town, the one with the bus stop that has the shortest way to the industry by road. A town across the water that is near only in a straight line is passed over when another town is nearer by road. How many people a town has does not matter. Then the stop in that town with the best balance of residents and distance: the residents in its range divided by the square of its distance by road. Stops with no residents, or not linked to the industry by road, are left out. The distance shown in the dialog is the one by road. When the dialog opens, the camera moves to that stop and a blue circle appears around it.
- The bus: the bus already running at that stop, else the bus you bought last, else the quietest bus on sale. Any bus on sale can be chosen instead.
- Buses: 1 to 4; it starts at 1 each time the dialog opens.
- Make the line: the line from the town stop to the industry's stop is made, the buses are bought, and the line window opens.
- When the industry already has a bus line, the dialog shows its name, its buses by model and the age of the oldest one. "Add buses" adds the chosen number of the chosen bus; "Replace" replaces every bus on the line with the chosen bus, after a confirmation.

It builds no stops, depots or roads. Buses need a road depot connected to the line. Without one the line is made all the same but no bus is bought: the dialog stays open and says why; build the depot and press "Add buses". When the depot the buses would come from is 2 km or more from the line's nearest stop, a yellow note gives its name and the distance, in case you forgot to build one nearby, and "Show depot" moves the camera to it. For a new line, the note appears once the line is made; no bus is bought until you press "Add buses". When no stop has residents in its range, or no such stop is linked by road, a yellow note says so: place a stop in a town, then open the dialog again.

The section is not shown for the Fishing Grounds, the Oil Platform and the Sand Dredger, which have no stop for buses.

Start it in a new game; adding it to a game in progress is not recommended.

mod.io: https://mod.io/g/transportfever3/m/industry-worker-bus

## 日本語

Transport Fever 3 の MOD です。**ボタン 1 つで、町から産業へ通勤バスを走らせます。** 産業ウィンドウの停留所タブにある「通勤バス」セクションのボタンを押すと小さなダイアログが開き、産業までの道のりがいちばん短い町の、住人の多いバス停と、その産業の停留所を結ぶバス路線を作って、バスを買えます。

労働者がいると産業の生産が上がりますが、労働者は旅客路線でしか来ません。そのため、路線が通うまで、産業には労働者が来ません。手で用意するには、産業ごとに、まわりに人のいるバス停を探し、停車 2 つの路線を作り、バスを買う必要があります。この MOD は、それを一度に行います。

- バス停：まず町を選びます。産業までの道のりがいちばん短いバス停のある町です。直線では近くても、海や川の向こうで遠回りになる町より、道のりの短い町を選びます。町の人口は関係しません。次に、その町のバス停のうち、住人の多さと近さの釣り合い（範囲の住人の数 ÷ 道のりの 2 乗）がいちばんよいものを選びます。住人のいないバス停と、産業まで道路でつながっていないバス停は選びません。ダイアログに出る距離も、道のりです。ダイアログを開くと、カメラがそのバス停へ動き、バス停のまわりに青い円が出ます。
- バス：そのバス停ですでに走っているバス、無ければ最後に買ったバス、それも無ければいま買えるバスのうち騒音のいちばん低いものを選びます。いま買えるほかのバスにも変えられます。
- 台数：1〜4 台。開くたびに 1 台に戻ります。
- 路線を作る：町のバス停から産業の停留所までの路線を作り、バスを買って、路線ウィンドウを開きます。
- 産業にバス路線がすでにあるときは、路線の名前、型ごとの台数、いちばん古いバスの年数を出します。「バスを追加」で、選んだバスを選んだ台数だけ追加します。「置き換え」で、確認のあと、路線のバスを全部、選んだバスに置き換えます。

停留所・車庫・道路は建てません。バスには、路線につながった道路車庫が要ります。車庫が無くても路線は作りますが、バスは買いません。そのときはダイアログが残り、理由を出します。車庫を設置してから「バスを追加」を押してください。バスの出る車庫が、路線のいちばん近い停留所から 2 km 以上離れているときは、車庫の名前と距離を黄色の文で知らせます。近くに車庫を設置し忘れたときに気づけます。「車庫を見る」を押すと、カメラがその車庫へ動きます。新しい路線では、路線を作ったあとにこの文が出ます。このとき、「バスを追加」を押すまで、バスは買いません。範囲に住人のいるバス停が無いとき、または道路でつながっていないときは、黄色の文で知らせます。町にバス停を設置してから、もう一度ダイアログを開いてください。

漁場・石油プラットフォーム・砂利採取場には、バスの止まれる乗り場が無いので、セクションは出ません。

新しいゲームで始めてください。途中での導入はおすすめしません。

## Development

- Unit tests: `luajit tests/run.lua`
- The e2e commands (remote probe): docs/e2e.md

License: MIT.
