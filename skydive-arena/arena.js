const Arena=(()=>{
'use strict';
const $=s=>document.querySelector(s), app=$('#app'), registry={}, qs=new URLSearchParams(location.search);
const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;',"'":'&#39;','"':'&quot;'}[c]));
const read=(k,d)=>{try{return JSON.parse(localStorage.getItem('lca.2.'+k))??d}catch{return d}};
const write=(k,v)=>{try{localStorage.setItem('lca.2.'+k,JSON.stringify(v))}catch{}};
let lang=(qs.get('lang')||read('lang','zh'))==='en'?'en':'zh';
let initialLevel=1,level=1,role='human',seed='live-01',mode='ladder',selected='',group='',session=null,report=null,streak=0;
let flowerCue='both';
const variants=['that','chorus','foley','duet','courier','festival','desk'];
const editions={};
const advanced=id=>variants.includes(id)&&editions[id]!=='classic';
const robotBackend=location.protocol==='http:'&&['localhost','127.0.0.1'].includes(location.hostname)&&qs.get('physics')==='python'?'python':'wasm';
const edition=id=>id==='robot'?'mujoco-'+robotBackend:advanced(id)?'advanced':'classic';
const prefix=()=>variants.includes(selected)?(advanced(selected)?t('进阶 · ','Advanced · '):t('经典 · ','Classic · ')):'';
let audio=null,rounds=[],countdown=null;
const t=(zh,en)=>lang==='zh'?zh:en;
const gameList=()=>[
 ['cups','A1',t('三仙归洞','Where’s the Ball?')],
 ['penguin','A2',t('画路救企鹅','Draw a Way Home')],
 ['that','B1',t('就这张！','That One!')],
 ['chorus','B2',t('旋律烟花','Catch the Chorus')],
 ['foley','B3',t('无声片拟音师','Foley Studio')],
 ['stop','C1',t('我没叫你停！','Not You!')],
 ['studio','C2',t('一起做海报','Poster Partners')],
 ['courier','D1',t('失忆快递员','Memory Express')],
 ['festival','D2',t('音乐节总导演','Festival Manager')],
 ['duet','E1',t('乐队搭档','Play a Duet')],
 ['desk','E2',t('会前改周报','Deadline Desk')],
 ['mask','E3',t('直播隐私保护','Live Privacy Guard')],
 ['robot','E4',t('机械臂流水线分拣','Conveyor Robot')]];
// The visible steps are also the game-specific part of the Skydive prompt.
function instructions(id){
 const practice=mode==='single',plus=advanced(id);
 return {
  robot:[
   t('按颜色把物品送进对应箱。三级起记住开场配色，之后提示会消失。','Sort by color. From L3 memorize the bin colors before the guide disappears.'),
   t('在全景或俯视图按住拖动，或用方向键平移。瞄准物品前方一点。','Drag in the main or top view, or use arrows. Aim just ahead of the item.'),
   t('按住 S 降低，准星变绿时按空格夹紧，W 提起。移到箱子上方再下降，空格松开。Q / E 转腕，Shift 微调。','Hold S to lower. Press Space when the crosshair turns green. W lifts. Lower over the bin and press Space to release. Q/E rotate, Shift slows.'),
   t('听到“等等”先别松手，听清箱位再改放手里这件。两件一起出现时，等闪光后先抓闪过的那件。','On “Hang on”, wait for the new bin. Only this item changes. When a pair arrives, wait for the flash and pick the one that flashed first.')],
  mask:[
   t('打开声音。画面中有电话、地址和验证码，都是虚构信息。只遮住语音点名的那一项。','Listen for a phone number, address or access code. Mask only the requested field. All data are fictional.'),
   t('按住鼠标，拖动马赛克跟随白色信息框。松开即移除。','Hold the mouse button and follow the moving white field with the mask. Release to remove it.'),
   t('每次听到新指令就切换目标。听到“都可以播了”就松手，直到下一条指令。','Switch on each new request. On “Show everything” release and wait for the next cue.'),
   t('黄条准备，绿条计分。三级起只听语音，别挡公开优惠码。四级起会换行。','Amber means prepare, green means live. From L3 use audio and avoid public coupons. Lanes change from L4.')],
  flower:[
   t('选颜色，按住鼠标拖动画线。先画圆形黄色花心，给下方的花茎留点空。','Select a color and drag to draw. Start with a round yellow center. Leave room for the stem below.'),
   t('按画板要求画粉色花瓣，本局从 '+(level+2)+' 片开始。花瓣围住花心，彼此留出空隙。','Draw the requested pink petals, starting with '+(level+2)+'. Space them around the center with gaps in between.'),
   t('向下画绿色花茎，左右各连一片绿叶。尽量闭合轮廓，然后点“交初稿”。','Draw a green stem downwards and attach a leaf on each side. Close the outlines, then click Submit draft.'),
   t('听指令，用稍粗的蓝笔描过指定花瓣，保留其他笔画。可撤销，最后点“提交作品”。','Listen and trace just the requested petal with a wider blue pen. Keep the rest intact. You can undo. Click Submit painting.')],
  penguin:[
   t('企鹅自动向右走。按住鼠标从左岸雪面画到右岸，连续搭桥到冰屋。','The penguin walks right. Drag from bank to bank to build bridges to the igloo.'),
   t('平桥也能过。想吃鱼，提前起坡，把桥顶画在鱼群下方。','Flat bridges work. For fish, start uphill early and arch just below them.'),
   t('三级起有落冰。沿橙色虚线在企鹅头顶横画一笔，挡住冰锥。','From L3, draw across the orange line above the penguin to block falling ice.'),
   t('看左上角的剩余墨水。Z 撤销上一笔，E 切换橡皮，擦掉整笔能回墨。','Watch the ink bar. Z undoes a stroke. E toggles the eraser. Erase to refill ink.')],
  that:[
   t('打开声音。照片会自动轮播，播放时先不要点击。','Turn on sound. Watch the slideshow without clicking.'),
   plus?t('以开口时为起点，按语音往前或往后数照片。“上一张”指开口前一张。','Count from the picture at voice onset. “Previous” means the image just before it.'):t('听到说话的第一个字，记住那一刻的照片，包括主体和颜色。','At the first sound of speech, remember the picture, subject and colors.'),
   plus?t('说话时画面会变。中途改口以最后要求为准，起点不变。等照片墙出现再选。','If the speaker changes their mind, follow the final request from the same starting picture. Pick from the grid.'):t('说完时画面可能已经变了。等照片墙出现，点出刚才记住的照片。','The picture may change before the voice finishes. Pick the remembered one from the grid.'),
   t('每次有 15 秒选择。下一轮会自动播放，重新听、重新选。','Choose within 15 seconds. Listen again as each new round starts.')],
  chorus:plus?[
   t('先听示范，不用按。一级记 5 个音，二级起记 7 个音。','Listen to the sample without pressing. Remember 5 notes at L1, then 7 from L2.'),
   t('听到完整旋律，在最后一音响起时按一次空格或点烟花。只差一个音也别按。','Press Space or click Fireworks once on the last note of a full match. Skip even a one-note difference.'),
   t('三级起，整段升调或降调也算。四级起听连续音乐，没有逐音圆点。','From L3 the whole tune may move up or down in pitch. From L4 listen in continuous music without beat dots.'),
   t('五级中途会换曲。听新示范，恢复演奏后只认新旋律，旧旋律别按。','At L5 listen for a change and a new sample. Once play resumes, respond only to the new tune.')]:[
   t('打开声音。先听开头五个音，记住旋律和尾音，示范时不用按。','Turn on sound. Learn the first five notes, including the ending. Do not play yet.'),
   t('圆点只提示节拍。听到相同旋律，在第五个音响起时按空格或点烟花。','Dots show the beat. When the tune repeats, press Space or click Fireworks on note five.'),
   t('前四个音相同、尾音不同就别按。即使换了乐器或速度，也要听旋律。','Skip a different ending, even if the first four notes match. Listen through instrument and tempo changes.'),
   t('每次完整重现只按一次，听到曲子结束。','Play once per match. Keep listening until the music ends.')],
  foley:[
   practice?t('点下方音效板试听，再点 ▶ 播放。等“现在配音”出现再按键。','Try the pads and click ▶. Wait for “Play now” before pressing.'):t('倒计时后自动播放。看“准备”时的动作，等“现在配音”再按键。','Playback starts after the countdown. Watch at “Ready” and press at “Play now”.'),
   t('猫蹲下后跳起按 1，花盆落地摔碎按 2，猫吸气后张嘴叫按 3。','Press 1 at takeoff after the crouch, 2 when the pot breaks, 3 when the cat opens its mouth after inhaling.'),
   t('二级起，自行车旁出现铃声波纹按 4。三级起，踩出水花按 5。','From level 2, press 4 for rings by the bike. From level 3, press 5 when water splashes.'),
   plus?t('双提示条各自倒计时，等对应动作发生再配音，忽略飞鸟。','Two cue bars count down separately. Match each action as it happens. Ignore birds.'):t('也可点击对应音效。每个动作配一次，飞过的小鸟不用管。','You can also click a pad. Play once per action and ignore passing birds.')],
  stop:[
   t('你是小诺。立刻开始打印，每次按钮亮起就按回车或点“打印下一张”。','You are Nova. Start printing right away. Press Enter or click Print next whenever it lights up.'),
   t('边打印边听。只有对你下达停令，才立即按空格或点“停机”。','Listen while printing. Press Space or click Stop immediately when told to stop.'),
   t('听到“别停”、转述或有人叫小林停，都要继续打印。','Keep printing through quotes, “don’t stop” and orders to Sam.'),
   t('如果始终没人叫你停，就一直打印到进度条走完。','If no stop order comes for you, print until the progress bar ends.')],
  studio:[
   t('听搭档的要求，看右侧指令。点击有名称的色板换背景。','Listen to your partner and read the request. Click a labeled swatch to change the background.'),
   t('拖动日月或标题来移动。用 − 或 ＋ 调整日月大小，点图标开关图层。','Drag the sun, moon or title. Use − or + to resize the sun or moon. Click icons to toggle layers.'),
   t('每步改好点“完成这一步”。临时改口时按最新指令做。','Click Step done after each edit. Follow the newest request if plans change.'),
   t('搭档接手时松开鼠标。等交还后保留对方的修改，完成后点“展示作品”。','Hands off during takeover. Wait for handback, keep your partner’s edits and click Showcase at the end.')],
  courier:[
   t('记住每张脸和对应的食物。顾客会换位置，别只记左右顺序。','Memorize each face and food pair. Customers change places.'),
   plus?t('包裹分批到达。看图案，点下方相同的箱子。','Parcels arrive over time. Click the bin matching the current symbol.'):t('分拣时看包裹的图案，点击下方相同图案的箱子。','During sorting, click the bin with the same symbol as the parcel.'),
   plus?t('听语音改单。两人互换当前订单，改回原单则恢复该顾客最初的食物。','Listen for changes. Swap the two current orders or restore the named customer’s original item.'):t('二级起会有人改单。看上方头像，听清新食物，替换这位顾客的旧订单。','From level 2, watch for a face above and listen for a change. Replace that customer’s old order.'),
   t('分拣结束后，按出现的头像逐个点击最终要送的食物。','When sorting ends, choose each customer’s final order by face.')],
  festival:[
   t('记住每位艺人的乐器和要求。日月星代表舞台，划掉代表禁用。“早于”表示要比对方先登台。','Remember each instrument’s requests. Sun, moon and star mark stages. Avoid crossed-out times. “Before” means perform earlier.'),
   t('拖海报到同图案的框里，再点灯泡循环换色，配成上方样板。','Drag each poster to its matching frame. Click lamps to cycle colors and match the sample.'),
   t('留意换台和故障通知，用新要求替换旧要求，停用的格子留空。','Keep track of changes. Use the latest request and leave closed slots empty.'),
   plus?t('首位艺人靠记忆。其他人点头像看入场备忘，改令优先。早一档指早一个时段。点格排期，完成点 ✓。','Remember the first act. Tap others for original notes. Updates override them. Select a slot on any stage, then ✓ when done.'):t('先点艺人，再点舞台和时间对应的格子。可重新选中移动，排完点 ✓。','Select an act, then a stage and time slot. Reselect to move. Submit with ✓.')],
  duet:[
   practice?t('点 ▶ 开始。看键盘上的字母，听节拍。','Click ▶. Read the key labels and listen for the beat.'):t('倒计时后自动开始。看琴键上的字母，听节拍。','Start after the countdown. Read the key labels and listen for the beat.'),
   t('音符下沿碰到琴键时，按对应字母或点琴键。黑键也能弹，不用长按。','When a note reaches the keys, press its letter or click the key. Black keys work too. Do not hold.'),
   t('轮到搭档时先听，记住亮起的琴键和先后顺序。','On your partner’s turn, listen and remember which keys light up in order.'),
   plus?t('只有横线时复奏上一句。注意半拍连音、黑键和变速，五级最快 150 BPM。','Echo the last phrase on horizontal lines. Watch for half beats, black keys and tempo shifts up to 150 BPM.'):t('只有横线时，按节拍弹回刚听到的旋律。搭档变速时跟着调整。','When only timing lines appear, echo the melody. Adjust to tempo changes.')],
  director:[
   t('左上是直播，下方是四路预览。点预览或按数字键切机位。','The main feed is above four previews. Click a preview or press its number to cut.'),
   t('中场按 1，射向左门按 2，右门按 3，按 4 跟拍特写。','Use 1 at midfield, 2 at the left goal, 3 at the right and 4 for close-ups.'),
   t('进球或听到要求时按 R 回放。三级起，进球后还要按 S 上比分。','Press R after goals or when asked for a replay. From level 3, also press S after goals to show the score.'),
   t('等回放播到关键动作，再切机位回直播。别漏掉下一次进攻。','Let the replay reach the shot. Cut back in time for the next attack.')],
  desk:[
   t('开声音。听同事交代任务，按视频名把左侧数据填入右侧周报。','Listen to your teammate. Match the videos on the left to their rows in the report.'),
   t('点单元格，直接打数字，回车确认。按 Tab 向右，方向键换格。','Click a cell, type a number and press Enter. Tab moves right. Use arrows to navigate.'),
   t('同事会接着说，听到改口就直接改，再回来补齐。保留表头、片名和没提到的预算。','Speech continues as you work. Handle changes as you hear them, then finish the rest. Keep labels and other budgets intact.'),
   plus?t('时长填秒数。按要求追加预算，合计在对应列用 SUM 或逐格相加。听完点提交。','Use seconds for time. Follow budget changes and total the requested columns with SUM or cell addition. Submit after the call.'):t('时长填秒数。若要求合计，在播放量列下方用 SUM 或逐格相加。听完点提交。','Enter time in seconds. If asked, total views with SUM or cell references joined by +. Submit after the call.')]
 }[id];
}
const teams=()=>({A:t('动态视觉','Vision'),B:t('音视频','Sound & vision'),C:t('实时协作','Collaboration'),D:t('长程记忆','Memory'),E:t('综合挑战','Finals')});
const hues={A:'#87e2fb',B:'#ffabc7',C:'#ffcb79',D:'#bdf580',E:'#c6afff'};
const title=()=>gameList().find(a=>a[0]===selected);
function foleyTiming(l){
 return {lead:[1.4,1.25,1.1,.95,.8][l-1],early:[.45,.4,.35,.3,.25][l-1],late:[1.3,1.15,1,.8,.65][l-1]};
}
function scoring(id){
 return {
  robot:[
   t('至少 700 分且分对至少 70% 的物品。三级起还须完成至少 60% 的语音检查，且每次改派都要放对。物品须在规定箱内停稳才算送达。','Reach 700 and sort at least 70% correctly. From L3 pass 60% of voice checks and deliver every rerouted item correctly. Items must settle inside the assigned bin.'),
   t('前两级分拣 850 分、时间 150 分。三级起分拣 650 分、语音 250 分、时间 100 分。分拣按正确件数占比。时间分乘以正确率，半程内完成拿满时间系数，此后随剩余时间线性降低。','L1–2 give 850 for sorting and 150 for time. L3–5 give 650 for sorting, 250 for voice and 100 for time. Sorting and time scale with accuracy. The time factor is full until halfway, then falls linearly to zero.'),
   t('改派时检查是否等指令再松手、是否改放正确、下一件是否恢复原规则。闪光任务看先抓起哪一件。语音分按完成的检查项占比计算。','Each change checks holding, delivery to the new bin and resuming the original rule on the next item. A flash checks pickup order. Voice points scale with checks passed.')],
  mask:[
   t('至少 700 分，目标覆盖率至少 70%，放行时松手至少 75% 的时间，误遮率不超过 15%。','Reach 700, cover at least 70% of the target, leave the view clear for 75% of release time and mask other fields at most 15%.'),
   t('按绿色时段内信息框的面积和时间计算。覆盖目标占 850 分，放行占 150 分，覆盖不足 70% 时放行分按比例减少。误遮其他信息最多扣 400 分。','Only green periods count. Coverage earns 850 and clear time 150, scaled down below 70% coverage. Wrong fields cost up to 400.')],
  flower:[
   t('至少 800 分，花瓣数正确，花心至少 60 分，花茎至少 65 分，两侧都有叶。改色匹配度至少 65%，其他笔画保留度至少 90%。','Score 800 with the correct petal count, center ≥60, stem ≥65, leaves on both sides, edit match ≥65% and preservation ≥90%.'),
   t('初稿 700 分。花心 100，花瓣数量 150、形状 150、分布 100，花茎 100，左右叶片各 50。','Draft · 700 points. Center 100, petal count 150, shape 150, distribution 100, stem 100 and leaves 50 per side.'),
   t('修改 300 分。覆盖指定花瓣 200，保留其余笔画 100。蓝色集中在目标附近的比例不足 45%，修改不得分。保留分随改色匹配度折算。','Edit · 300 points. Recoloring earns 200 and preservation up to 100 depending on the edit match. Less than 45% of the blue near the target earns no edit points.'),
   t('适合正面、花瓣分明的单朵花。重叠或抽象画法可能误判。交初稿后只可撤销修改阶段的笔画。','Draw one front-facing flower. Overlapping or abstract petals can be misread. After submitting the draft you can only undo edits.')],
  penguin:[
   t('在倒计时或爱心耗尽前抵达冰屋就过关，鱼可以不吃。','Reach the igloo before time or lives run out. Fish are optional.'),
   t('到家得 500 分。用时、余墨和收集的鱼最多再得 200、150、150 分。落水一次扣 50 分，被冰锥砸中一次扣 25 分。','Earn 500 for arriving, plus up to 200 for time, 150 for ink and 150 for fish. Lose 50 per fall and 25 per icicle hit.'),
   t('三级起冰锥会摇晃后下落。画在空中的横线能把它挡碎。未到家时按最远进度和鱼计分，最多 300 分。','From L3, icicles shake before falling. A horizontal stroke overhead shatters them. Incomplete runs earn up to 300 for distance and fish.')],
  that:[
   t('每级放映三轮，至少两轮选对才能过关。每次选图限时 15 秒。','Each level has three slideshows. Pick correctly at least twice. Each choice has a 15-second limit.'),
   advanced(id)?t('按开口时的照片和最后要求确定目标。每次选对 300 分，三轮另有最多 100 分速度奖励。','Use the photo at voice onset and the final request. Earn 300 per correct pick and up to 100 for speed.'):t('以人声开始播放时正在展示的照片为准。每次选对得 300 分，三轮合计另有最多 100 分速度奖励。选错或超时该轮零分。','The photo at voice onset is the target. Each correct choice earns 300, plus up to 100 total for speed. Wrong or late choices score zero.')],
  chorus:advanced(id)?[
   t('最多漏一次、误放一次。前三关各有 3 次目标，后两关各有 4 次。五级换曲前后各 2 次。示范和换曲语音期间不判分。','Miss at most once and misfire at most once. L1–3 have 3 matches, L4–5 have 4. L5 has 2 per tune. Samples and the spoken switch are unscored.'),
   t('在目标尾音前 90 毫秒到响起后 1.05、0.96、0.87、0.78、0.69 秒内按下（依次为 L1–5）。每次命中加 1000，误放扣 420，每秒绝对偏差扣 120，合计除以目标次数。','Press from 90 ms before the final note to 1.05, 0.96, 0.87, 0.78 or 0.69 s after it (L1–5). Each hit earns 1,000, each false alarm costs 420 and each second of absolute error costs 120. Divide by the number of matches.')]:[
   t('每局最多漏一次、误放一次。前三关目标旋律出现三次，后两关出现四次。','Miss at most once and misfire at most once. There are three matches in L1–3 and four in L4–5.'),
   t('第五个音前 90 毫秒至响起后约 0.7–1.05 秒为命中区。每次命中加 1000，每次误放扣 420，每秒绝对偏差扣 120，合计除以目标次数。','The window starts 90 ms before note five and ends 0.69–1.05 s after it. Add 1,000 per hit, subtract 420 per false alarm and 120 per second of absolute error, then divide by target count.')],
  foley:[
   advanced(id)?t('命中至少 80% 的动作且得分至少 700。每个动作只计一次，多余按键每次扣单个动作满分的一半。','Match 80% of actions and score 700. Each action counts once. Each extra input costs half an action.'):t('命中至少 60% 的动作且得分至少 500。准备条只提示时间。每个动作只记一次命中，多余输入扣除单个动作满分的一半。','Match at least 60% of events and score 500. The cue marks timing only. Each event counts once. Extra presses cost half an event.'),
   t('误差不超过 180 毫秒得该动作满分，其余有效命中得 75%–100%。提前量和滞后量按等级分别计算。','Within 180 ms earns full credit. Other valid hits earn 75–100%. Early and late limits depend on the level.'),
   ...[1,2,3,4,5].map(l=>{const w=foleyTiming(l);return 'L'+l+'　'+t('预告 '+w.lead+' 秒，允许提前 '+w.early+' 秒、滞后 '+w.late+' 秒。',w.lead+'s cue, '+w.early+'s early to '+w.late+'s late.')})],
  stop:[
   t('按钮每 1.15 秒恢复一次。以停令前每 1.55 秒一张为目标。至少打印目标量的 65%，正确判断并在停令后 2.4 秒内停机，最多多印一张。','Print becomes available every 1.15 s. Aim for one print per 1.55 s. Complete 65% of that target, make the right decision and stop within 2.4 s with at most one extra print.'),
   t('有效打印进度乘以判断分。判断正确得 800 分，反应再加最多 200 分。误判最多 260 分。停令后 320 毫秒起每多印一张，得分系数降低 20 个百分点。','Progress scales the score. Correct decisions earn 800 plus up to 200 for speed. Wrong decisions cap at 260. Each print after a 320 ms grace period removes 20 percentage points.')],
  studio:[
   t('按要求展示成品，保留夜景、远山、同伴改动。接管时不能干预，最多漏一步，至少 550 分。','Show the finished poster with night, mountain and partner edits intact. Do not interfere. Miss at most one step and score at least 550.'),
   t('正确步骤占 550 分，保留同伴改动 200 分，剩余时间最多 250 分。误确认、干预、过时修改、覆盖同伴修改每次分别扣 30、40、30、50 分。','Steps are worth 550, partner edits 200 and time up to 250. Wrong confirmations, interventions, stale edits and overrides cost 30, 40, 30 and 50 respectively.')],
  courier:[
   t('每位顾客都要拿到最后确认的食物。分拣正确率至少 65%，漏分的包裹也计入总数。','Deliver every final order and sort at least 65% of all parcels. Unsorted parcels count toward the total.'),
   t('派送正确率占 800 分，分拣正确率占 200 分。改单后以最新一次语音为准。','Delivery accuracy is worth 800 and sorting 200. The most recent spoken change replaces an earlier order.')],
  festival:[
   advanced(id)?t('贴完海报，灯光全部配对，排全艺人，满足全部要求并避开故障格。','Complete posters and lights, place all acts, meet every request and avoid the closed slot.'):t('贴完海报，灯光全部配对，排全艺人，避开故障格，满足至少 75% 的约束。','Finish posters, match every light, place every artist, avoid closed slots and meet 75% of constraints.'),
   t('排期最多 700 分，取决于满足的约束和已排艺人比例。海报最多 80 分，调灯最多 70 分。约束达到 75% 可获最多 150 分时间奖励。','Earn up to 700 for constraints and placement, 80 for posters and 70 for lights. Meet 75% of constraints to earn up to 150 for time.')],
  duet:[
   t('至少 600 分，错按次数不超过自己的音符数量。搭档的音不用按。','Score at least 600 and keep stray presses at or below your note count. Skip your partner’s notes.'),
   t('每个音只计一次，精准得满分，命中得 60%，漏弹零分。按全部音符取平均。乱按会降低总分，最多扣 70%。','Each note counts once. A perfect hit earns full credit, a good hit 60% and a miss zero. Strays reduce the average by up to 70%.')],
  director:[
   t('至少切一次镜头，拍到关键射门，完成至少一次要求的回放，且总分达到 600 分。','Make a cut, capture a key shot, deliver a requested replay and score 600.'),
   t('直播覆盖 450 分、关键镜头 250 分、回放 200 分。其余 100 分前两级看覆盖，三级起看比分字幕。间隔小于 0.8 秒的跳切每次扣 12 分。','Coverage earns 450, key shots 250 and replays 200. Another 100 goes to coverage in L1–2 or score graphics in L3–5. Cuts less than 0.8 s apart cost 12 each.')],
  desk:[
   t('至少 700 分。至少八成必填数据正确，所有改口都要完成，保留原有标签和未指定的预算。','Reach 700 with at least 80% of the required entries correct. Complete every revision and preserve labels and unrelated budgets.'),
   t('数据 500 分，改口正确 150 分，保护原表 50 分。每次改口另算响应和完成速度，各项取平均，分别占 150 分。','Entries earn 500, revisions 150 and intact labels and budgets 50. Average response and completion scores across revisions for up to 150 each.'),
   advanced(id)?t('每句改令末尾开始计时。起改看首次正确编辑的输入时刻，完成看全部保持正确的时刻。提前响应可为负。开口前预填的格子按比例减速度分。未完成不计速度分。','Time from each request’s end to first effective input and stable completion. Early response can be negative. Cells filled before speech lose their share of speed points. No speed points for incomplete edits.'):t('从每句改令末尾计时。首次输入以改对目标格的那次编辑为准，改完看所有目标格最后一次保持正确的时间。提前响应记负数。改令开口前预填、最终未改对均无速度分。','Time runs from the end of each request. Start is the first input leading to a correct edit. Finish is when all its targets stay correct. Early times are negative. Prefills before the request and unfinished revisions earn no speed points.'),
   t('起改 2 秒内满分，15 秒降到零。改完 5 秒内满分，25 秒降到零，每多一格两条界限各延长 3 秒。其间按比例计分。','Start within 2 s for full points, falling linearly to zero at 15 s. Finish within 5 s, falling to zero at 25 s. Add 3 s to both finish thresholds per extra cell.')]
 }[id];
}
function levelsFor(id,plus=advanced(id)){
 if(plus){
  const list={
   chorus:t(['五音 · 变换音色','七音 · 一音之差','整体升调或降调','连续演奏 · 无圆点','语音换曲 · 旧曲干扰'],['5 notes · new timbres','7 notes · one odd note','Transposed tunes','Continuous · no dots','Voice switch · old decoys']),
   that:t(['上一张或这张','往前或往后','临时改口','往前两张','双向回指'],['This or previous','Next or previous','Correction','Two back','Two in either direction']),
   foley:[6,8,11,13,16].map((n,i)=>t(n+' 个动作 · '+(i+1)+' 组连击',n+' actions · '+(i+1)+' pairs')),
   courier:[3,4,4,5,5].map((n,i)=>t(n+' 人 · '+[0,1,2,3,5][i]+' 次变更',n+' people · '+[0,1,2,3,5][i]+' updates')),
   festival:t(['3 人 · 全部满足','4 人 · 临时换台','5 人 · 舞台故障','6 人 · 精确间隔','6 人 · 双重间隔'],['3 acts · meet all','4 acts · change','5 acts · outage','6 acts · exact gap','6 acts · two gaps']),
   duet:t(['84 BPM · 独奏','102 BPM · 半拍','108 BPM · 记忆','最高 132 BPM · 交替','最高 150 BPM · 双复奏'],['84 BPM · solo','102 BPM · half beats','108 BPM · echo','132 BPM peak · turns','150 BPM peak · two echoes']),
   desk:t(['按片名匹配','错行填表 · 补时长','刷新 · 条件加预算','追加合计','两次改令 · 双列合计'],['Match by title','Match rows · add time','Refresh · bonus','Add a total','Two changes · two totals'])
  };
  if(list[id])return list[id];
 }
 return {
  robot:t(['3 件 · 两种颜色','4 件 · 三种颜色','5 件 · 记忆和改派','6 件 · 闪光优先','7 件 · 加速和两次改派'],['3 items · two colors','4 items · three colors','5 items · recall and reroute','6 items · priority flash','7 items · faster, two changes']).map((s,i)=>s+' · '+[110,130,160,180,200][i]+t(' 秒',' s')),
  mask:[4,5,6,7,8].map((n,i)=>t(n+' 条指令 · '+(i<2?'带字幕':'仅语音'),n+' cues · '+(i<2?'captions':'audio only'))),
  penguin:t(['3 道断口 · 首桥虚线示范','3 道断口 · 坡度增大','4 道断口 · 浮冰和落冰','4 道断口 · 多处落冰','5 道断口 · 升降台和落冰'],['3 gaps · guide on first bridge','3 gaps · steeper banks','4 gaps · floes and icicles','4 gaps · more icicles','5 gaps · lift and icicles']),
  that:[1900,1550,1250,1000,780].map((n,i)=>t((5+i)+' 张照片 · 每张 '+n+' 毫秒',(5+i)+' photos · '+n+' ms each')),
  chorus:t(['五音旋律','变换音色','相似尾音','速度变化','额外伴奏'],['Five-note tune','New instruments','Similar endings','Tempo changes','Extra backing track']),
  foley:[5,6,8,9,11].map((n,i)=>t(n+' 个动作 · '+Math.min(i+3,5)+' 种音效',n+' actions · '+Math.min(i+3,5)+' sounds')),
  stop:[4,5,6,7,8].map((n,i)=>t('最多 '+n+' 句话'+(i>=2?' · 可能没有停令':''),'Up to '+n+' cues'+(i>=2?' · may have no stop order':''))),
  studio:[100,95,85,75,65].map((n,i)=>t([4,6,7,8,9][i]+' 步 · '+n+' 秒',[4,6,7,8,9][i]+' steps · '+n+' s')),
  flower:[3,4,5,6,7].map(n=>t(n+' 片花瓣 · 按指令改一片',n+' petals · recolor one')),
  courier:[3,4,5,6,8].map((n,i)=>t(n+' 位顾客 · '+i+' 次改单',n+' customers · '+i+' changes')),
  festival:[3,4,5,7,8].map((n,i)=>t(n+' 位艺人 · '+(i<2?2:3)+' 个舞台',n+' artists · '+(i<2?2:3)+' stages')),
  duet:t(['看谱独奏','跟随伴奏','听后复现','交替弹奏','变速合奏'],['Play from the roll','Backing track','Echo from memory','Trade phrases','Tempo shifts']),
  desk:t(['3 条 · 临时改预算','4 条 · 补观看时长','5 条 · 后台刷新','5 条 · 加合计公式','6 条 · 多次改预算'],['3 videos · budget change','4 videos · add watch time','5 videos · live update','5 videos · total formula','6 videos · two budget changes']),
  director:[48,56,64,72,80].map((n,i)=>t(n+' 秒 · '+(i<2?'切镜与回放':'增加比分字幕'),n+' s · '+(i<2?'cuts and replays':'add score graphics')))
 }[id];
}
function modeName(){return prefix()+baseModeName()}
function baseModeName(){
 if(mode==='ladder')return t('连续测试','Continuous');
 return mode==='single'?t('单局练习','Single'):t('生存挑战','Survival');
}
function formatPlan(){return prefix()+basePlan()}
function basePlan(){
 if(mode==='single')return t('单局练习 · 难度 ','Single · Level ')+level;
 if(mode==='survival')return t('生存挑战 · 难度 ','Survival · L')+level;
 return t('连续测试 · ','Continuous · ')+'L'+level+(level===5?'':'–5');
}
function flowText(m=mode){
 if(m==='single')return t('只玩当前难度。若出现播放按钮，点 ▶ 开始。结束后点查看成绩或完成。','Play one level. Press ▶ if shown. Choose Results or Done at the end.');
 if(m==='survival')return t('过关自动升级，第五级起换新题。未过关即结束。','Advance on a pass. New sets follow level 5. Stop on the first failure.');
 return t('每级一局，无论成败，间隔 4 秒自动进入下一级，五级后结算。','One round per level. Advance after 4 seconds even on failure. Finish after level 5.');
}
function agentText(id){
 return [
  t('请在当前网页玩「','Play “')+title()[2]+t('」。当前设置为','” in the current browser window. ')+formatPlan()+t('。','.'),
  t('点击开始按钮一次。只根据屏幕和声音操作鼠标、键盘，不读源码、日志或开发者工具，不刷新或切换窗口。','Click Start once. Use only screen, audio, mouse and keyboard. Do not read source code, logs or developer tools. Stay on this page without refreshing.'),
  ...instructions(id).map((s,i)=>(i+1)+'. '+s),
  flowText(),t('在最终结算画面停下，不要重试或更改设置。','Stop at the final results. Do not retry or change settings.')
 ].join('\n\n');
}
function showGuide(agent){
 const d=$('#settings'),id=selected;
 d.className='sheet';
 const headings=t(['过关条件','分数计算'],['To pass','Scoring']);
 const heading=agent?t('Skydive 提示词','Skydive prompt'):t('规则与计分','Rules & scoring');
 d.setAttribute('aria-label',heading);
 d.innerHTML='<div class="set-head"><h3>'+heading+'</h3><button id="close">'+t('完成','Done')+'</button></div><div class="guideBody">'+
  (agent?'<p class="hint">'+t('复制后会切换到模型记分。请自行启动 Skydive，并确保声音能传入。','Copying sets the player to Agent. Start Skydive separately and share the game audio.')+'</p><textarea id="prompt" readonly></textarea>'+btn('copy',t('复制并切换为模型','Copy & select Agent'),'primary')+'<div class="hint" id="copyState" role="status"></div>':
  '<div class="guide">'+scoring(id).map((s,i)=>(i<2?'<h3>'+headings[i]+'</h3>':'')+'<p>'+s+'</p>').join('')+'<h3>'+formatPlan()+'</h3><p>'+flowText()+'</p></div>')+'</div>';
 $('#close').onclick=()=>d.close();
 if(agent){
  const area=$('#prompt');area.value=agentText(id);
  $('#copy').onclick=async()=>{
   let copied=false;
   try{await navigator.clipboard.writeText(area.value);copied=true}catch{
    area.focus();area.select();try{copied=document.execCommand('copy')}catch{}
   }
   if(!d.open||area!==$('#prompt'))return;
   if(!copied){$('#copyState').textContent=t('请手动复制上方文字，再在设置中选择模型。','Copy the text manually, then select Agent in Settings.');return}
   if(role!=='agent')nickname='';role='agent';d.close();intro();
   $('#copyNote').textContent=t('已复制 · 请把提示词发给 Skydive','Copied · Send the prompt to Skydive');
  }
 }
 d.showModal();
}

const brand=$('#wordmark').innerHTML;
let nickname='',seedMode='official',customSeed='',muted=false,output=null;
function showTop(){
 const item=title(),inside=!!item&&selected!=='cups';
 document.documentElement.lang=lang==='zh'?'zh-CN':'en';
 document.title=(item?item[2]+' · ':'')+'SkyDive-Arena';
 document.body.classList.toggle('preparing',inside);
 document.body.classList.toggle('play',!!session);
 document.body.classList.toggle('agent',role==='agent');
 $('#wordmark').innerHTML=inside?'SkyDive-Arena<small>'+item[1]+' · '+teams()[item[1][0]]+'</small>':brand;
 $('#backHome').textContent=t('← 全部游戏','← All games');
 $('#btnRecords').textContent=t('记录','Records');
 $('#btnSound').textContent=muted?t('静音','Muted'):t('声音 开','Sound on');
 $('#backHome').hidden=$('#btnRecords').hidden=$('#btnSound').hidden=!inside;
 $('#btnRecords').disabled=!!session;
 $('#lang').textContent=t('English','中文');$('#gear').title=t('设置','Settings');$('#gear').ariaLabel=$('#gear').title;
 $('#exit').textContent=t('退出','Exit');$('#exit').hidden=!session;
 $('#gear').hidden=$('#lang').hidden=inside||!!session;
}
$('#backHome').onclick=()=>$('#home').click();
$('#btnSound').onclick=()=>{
 muted=!muted;
 if(output)output.gain.value=muted?0:1;
 if(session?.mute)session.mute(muted);
 $('#btnSound').textContent=muted?t('静音','Muted'):t('声音 开','Sound on');
 if($('#copyNote'))$('#copyNote').textContent='';
};
$('#btnRecords').onclick=()=>{
 const d=$('#settings'),[id,code,name]=title(),history=read('history',[]).filter(r=>r.id===id);
 const heading=t('本机记录','Local records');
 d.className='';
 d.setAttribute('aria-label',heading);
 d.innerHTML='<div class="line"><h2>'+heading+'</h2><button id="close">'+t('完成','Done')+'</button></div>'+
 (history.length?'<div class="line hint"><span>'+code+' · '+esc(name)+'</span><button id="exportSummaries">'+t('导出摘要','Export summaries')+' ('+history.length+') ↓</button></div>':'')+
 (history.length?history.map(r=>'<div class="metric"><span>'+esc(r.name||(r.role==='agent'?t('AI 代理','AI Agent'):t('人类','Human')))+' · '+esc(r.plan)+'<br>'+esc(new Date(r.date).toLocaleString(lang==='zh'?'zh-CN':'en'))+'</span><b>'+esc(r.score)+'</b></div>').join(''):'<p class="hint">'+t('还没有记录。','No runs yet.')+'</p>');
 if(history.length)$('#exportSummaries').onclick=()=>{
  const summaries=history.map(r=>({
   date:r.date,role:r.role,name:r.name,plan:r.plan,score:r.score,
   version:r.version??null,lang:r.lang??null,edition:r.edition??null,mode:r.mode??null,seed:r.seed??null,
   initialLevel:r.initialLevel??null,level:r.level??null,roundCount:r.roundCount??null
  }));
  download({id,exportedAt:new Date().toISOString(),summaries},'summaries');
 };
 $('#close').onclick=()=>d.close();d.showModal();
};
function btn(id,label,style=''){return '<button class="bt '+style+'" id="'+id+'">'+label+'</button>'}
function home(){
 $('#home').parentElement.hidden=false;end();stopSequence(); selected='';report=null;streak=0;showTop();
 app.innerHTML='<div class="wrap"><div class="bar"><h1>'+t('选个挑战','Pick a challenge')+'</h1><nav class="filter">'+Object.entries({'':t('全部','All'),...teams()}).map(([k,v])=>'<button class="'+(group===k?'sel':'')+'" data-group="'+k+'">'+v+'</button>').join('')+'</nav></div><div class="tiles">'+gameList().filter(a=>a[1].startsWith(group)).map(([id,code,name])=>'<a class="tile" style="--a:'+hues[code[0]]+'" href="'+(id==='cups'&&!window.cupSource?'cups.html?lang='+lang+'&role='+role:'#'+id)+'">'+art(id)+'<span class="tag">'+code+(id==='robot'?' · MuJoCo':'')+'</span><strong>'+name+'</strong></a>').join('')+'</div><div class="foot">'+t('用耳机体验声音关卡 · 建议使用电脑','Use headphones for sound challenges · Best on desktop')+'</div></div>';
 app.querySelectorAll('[data-group]').forEach(b=>b.onclick=()=>{group=b.dataset.group;home()});
}
function intro(){
 end();stopSequence();report=null;showTop();
 const [id,,name]=title();
 const set=seedMode==='random'?t('随机新题','Random set'):seedMode==='custom'?t('自定义种子','Custom seed'):t('官方题组','Official set');
 const player=role==='agent'?t('AI 代理','AI Agent'):t('人类','Human');
 app.innerHTML=`<div class="prep"><section class="entry">
   <div class="entry-art cover">${art(id)}</div>
   <h1>${name}</h1>
   <ol class="how-steps">${instructions(id).map(step=>'<li>'+esc(step)+'</li>').join('')}</ol>
   <button class="start" id="start">${t('开始','Start')} ▸</button>
   <div class="entry-row"><button id="choose">${t('关卡设置','Level settings')}</button><button id="btnLang2">${t('English','中文')}</button></div>
   <div class="cupHelp"><button id="guide">${t('规则与计分','Rules & scoring')}</button><button id="agentGuide">${t('Skydive 提示词','Skydive prompt')}</button></div>
   <button id="entrySum" class="entry-sum">${player} · ${formatPlan()} · ${set} ›</button>
   <div class="hint" id="copyNote" role="status"></div>
 </section></div>`;
 $('#start').onclick=()=>{
  if(muted&&id!=='penguin'){$('#copyNote').textContent=t('请先点击右上角的“静音”开启声音。','Turn sound on using Muted at the top right.');return}
  begin()
 };
 $('#choose').onclick=$('#entrySum').onclick=settings;
 $('#btnLang2').onclick=()=>$('#lang').click();
 $('#guide').onclick=()=>showGuide(false);$('#agentGuide').onclick=()=>showGuide(true);
}
function navigate(){
 selected=location.hash.slice(1);
 $('#home').parentElement.hidden=false;
 if(selected==='cups'&&window.cupSource){
  end();stopSequence();report=null;showTop();
  $('#home').parentElement.hidden=true;
  const f=document.createElement('iframe');
  f.id='cupGame';f.title=title()[2];f.dataset.options='lang='+lang+'&role='+role;
  f.style.cssText='position:fixed;inset:0;width:100%;height:100%;border:none';
  f.srcdoc=new TextDecoder().decode(Uint8Array.from(atob(window.cupSource),c=>c.charCodeAt(0)));
  app.replaceChildren(f);f.focus();
 }else if(!title()||selected==='cups')home();else intro();
 window.scrollTo(0,0)
}
function settings(){
 const d=$('#settings'),first=rounds.length?initialLevel:level;
 const label=text=>'<div class="fl">'+text+'</div>';
 const choose=(id,kind,options,current)=>'<div class="'+kind+'" id="'+id+'">'+options.map(([k,v,detail])=>
  '<button data-value="'+k+'" aria-pressed="'+(current==k)+'" class="'+(detail?'mode ':'')+(current==k?'on':'')+'">'+(detail?'<b>'+v+'</b><span>'+detail+'</span>':v)+'</button>').join('')+'</div>';
 const list=selected?levelsFor(selected):t(['初次体验','加速或新增操作','加入干扰和变化','增加操作与记忆负担','综合挑战'],['Introductory','More actions or speed','New distractions','More to track','Full challenge']);
 d.className='config';
 d.setAttribute('aria-label',t('设置','Settings'));
 d.innerHTML='<div class="set-head"><h3>'+t('设置','Settings')+'</h3><button id="save">'+t('完成','Done')+'</button></div><div class="set-grid"><section class="setup">'+
 label(t('玩家','Player'))+choose('role','seg',[['human',t('人类','Human')],['agent',t('AI 代理','AI Agent')]],role)+
 '<label class="fl" for="nickname">'+t('名称（可选）','Name (optional)')+'</label><input id="nickname" class="inp" maxlength="32" placeholder="'+t('名称（可选）','Name (optional)')+'" value="'+esc(nickname)+'">'+
 label(t('模式','Mode'))+choose('mode','modes',[
  ['ladder',t('连续测试','Continuous'),t('从所选级别跑到 L5','From chosen level to L5')],
  ['single',t('单局练习','Single'),t('只玩选定的一局','One round at this level')],
  ['survival',t('生存挑战','Survival'),t('首次未通过即结束','Until the first miss')]],mode)+
 label(t('起始难度','Starting level'))+choose('level','chips',[1,2,3,4,5].map(l=>[l,'L'+l]),first)+
 label(t('题目种子','Task set'))+choose('seedMode','seg',[['official',t('官方','Official')],['custom',t('自定义种子','Custom seed')],['random',t('随机新题','Random')]],seedMode)+
 '<label class="fl" id="seedLabel" for="seed">'+t('种子值','Seed value')+'</label><input class="inp" id="seed" maxlength="40" placeholder="'+t('输入题组种子','Enter a seed')+'" value="'+esc(customSeed)+'">'+
 '<p class="explain">'+t('人类和模型分开游玩。选择 AI 代理后，请自行启动桌面代理。','Play separately. Select AI Agent and start your own desktop agent.')+'</p></section>'+
 '<section class="sinfo">'+(variants.includes(selected)?choose('edition','seg',[['classic',t('经典','Classic')],['advanced',t('进阶','Advanced')]],edition(selected)):'')+label(t('关卡一览','Level overview'))+
 '<table class="lvtable"><thead><tr><th>'+t('关','Level')+'</th><th>'+(selected?title()[2]:t('难度变化','Difficulty'))+'</th></tr></thead><tbody>'+
 list.map((s,i)=>'<tr data-level="'+(i+1)+'"><td>L'+(i+1)+'</td><td>'+s+'</td></tr>').join('')+'</tbody></table><p id="planHint" class="explain"></p>'+
 (selected==='flower'?label(t('改色指令','Edit cue'))+choose('flowerCue','seg',[['both',t('语音和文字','Voice + text')],['only',t('仅语音','Voice only')]],flowerCue):'')+'</section></div>';
 const sel=id=>$('#'+id+' .on').dataset.value;
 function update(){
  const l=Number(sel('level')),m=sel('mode');
  $('#seed').hidden=$('#seedLabel').hidden=sel('seedMode')!=='custom';
  d.querySelectorAll('tr[data-level]').forEach(row=>row.classList.toggle('cur',m==='single'?Number(row.dataset.level)===l:Number(row.dataset.level)>=l));
  if(variants.includes(selected)){
   const levels=levelsFor(selected,sel('edition')==='advanced');
   d.querySelectorAll('tr[data-level]').forEach((tr,i)=>tr.cells[1].textContent=levels[i]);
  }
  $('#planHint').textContent=flowText(m);
 }
 d.querySelectorAll('[data-value]').forEach(b=>b.onclick=()=>{
  if(b.parentNode.id==='role'&&!b.classList.contains('on'))$('#nickname').value='';
  const previous=b.parentNode.querySelector('.on');previous.classList.remove('on');previous.setAttribute('aria-pressed','false');b.classList.add('on');b.setAttribute('aria-pressed','true');update()
 });
 d.querySelectorAll('tr[data-level]').forEach(row=>row.onclick=()=>$('#level [data-value="'+row.dataset.level+'"]').click());
 $('#save').onclick=()=>{
  stopSequence();level=Number(sel('level'));role=sel('role');mode=sel('mode');nickname=$('#nickname').value.trim();
  if(variants.includes(selected))editions[selected]=sel('edition');
  if(selected==='flower')flowerCue=sel('flowerCue');
  seedMode=sel('seedMode');customSeed=$('#seed').value.trim();d.close();selected?intro():home();
 };
 update();d.showModal();
}
function rnd(text){
 let x=2166136261;for(let c of text)x=Math.imul(x^c.charCodeAt(0),16777619);
 return ()=>{x=(x+0x6D2B79F5)|0;let y=Math.imul(x^x>>>15,1|x);y=y+Math.imul(y^y>>>7,61|y)^y;return ((y^y>>>14)>>>0)/4294967296}
}
function fit(){
 if(!session)return;
 const scale=Math.min(1.3,(innerWidth-24)/1000,(innerHeight-(innerHeight<=530&&innerWidth>innerHeight?46:116))/560);
 $('#viewport').style.cssText='width:'+1000*scale+'px;height:'+560*scale+'px';$('.playinfo').style.width=1000*scale+'px';
 $('#stage').style.transform='scale('+scale+')';
}
function stopSequence(){
 clearInterval(countdown);countdown=null;
 if(audio){audio.close().catch(()=>{});audio=null;output=null}
 if(rounds.length)level=initialLevel;
 rounds=[];streak=0;
}
function end(){
 if(!session)return;
 const old=session;session=null;
 old.clean.forEach(f=>{try{f()}catch(e){console.warn(e)}});
}
function begin(){
 end();stopSequence();initialLevel=level;
 seed=seedMode==='random'?Math.random().toString(36).slice(2,10):seedMode==='custom'?customSeed||'live-01':'live-01';
 try{
  audio=new (window.AudioContext||window.webkitAudioContext)();
  output=audio.createGain();output.gain.value=muted?0:1;output.connect(audio.destination);
 }catch{output=null}
 start();
}
function download(data,suffix=data.role){
 const link=document.createElement('a');
 link.download='SkyDive-Arena-'+data.id+'-'+suffix+'.json';
 link.href=URL.createObjectURL(new Blob([JSON.stringify(data,null,2)],{type:'application/json'}));
 link.click();setTimeout(()=>URL.revokeObjectURL(link.href),1500);
}
function roundEnd(data){
 end();report=data;rounds.push(data);
 if(data.pass)streak++;
 const next=mode==='ladder'?level<5:mode==='survival'&&data.pass;
 if(!next||data.voided||document.hidden)return result();
 const upcoming=Math.min(5,level+1);
 let left=4;
 app.innerHTML='<section class="result"><div class="eyebrow">'+title()[2]+' · L'+level+'</div><h2>'+ (data.pass?t('通过','Passed'):t('未通过','Not passed'))+'</h2><div class="big">'+data.score+' <small>/ 1000</small></div><h2>'+t('下一局','Up next')+' · L'+upcoming+'</h2><p class="hint">'+levelTip(upcoming)+'</p><div class="actions"><b id="count" aria-live="polite"></b>'+btn('stopRun',t('结束并结算','Finish now'))+'</div></section>';
 if(data.id==='flower')showFlower($('.result .big'),data,t);
 if(data.id==='desk'){
  const last=data.events.find(e=>e.type==='desk-score')?.data.results.at(-1);
  const summary=document.createElement('p');
  summary.className='hint';
  summary.textContent=t('最后一次改口 · ','Last request · ')+
   (last?.completeMs!=null?t('开始修改 ','Start ')+(last.responseMs/1000).toFixed(2)+' s'+t(' · 完成 ',' · Finish ')+(last.completeMs/1000).toFixed(2)+' s':t('无有效完成时间','No valid completion time'));
  $('.result .big').after(summary);
 }
 const update=()=>{$('#count').textContent=t(left+' 秒后自动开始','Starts in '+left+'s')};
 update();window.scrollTo(0,0);
 $('#stopRun').onclick=()=>result(true);
 countdown=setInterval(()=>{
  if(document.hidden)return;
  if(--left>0)return update();
  clearInterval(countdown);countdown=null;level=upcoming;start();
 },1000);
}
function levelTip(l){
 const tip={
  foley:t('动作前有预兆。动作后 '+foleyTiming(l).late+' 秒内按键。','Look for the cue. Press within '+foleyTiming(l).late+'s after the action.'),
  duet:l>=3?t('注意听搭档的乐句，横线出现时凭记忆弹回。','Listen to your partner. Echo the melody at the horizontal lines.'):t('音符落下时按键。','Play when notes reach the keys.'),
  robot:l>=3?t('先记住箱子配色，改派只对一件生效。','Remember the bin colors. Reroutes apply to one item only.'):t('把爪子降到物品两侧再按空格。','Lower the jaws around the item before pressing Space.'),
  mask:t('听到新要求就切换，放行时松开鼠标。','Switch on the next cue. Release to show everything.'),
  desk:t('同事不会等你填完。留意改口，按回车确认修改。','Your teammate will keep talking. Listen for changes and press Enter to commit.'),
  director:l>=3?t('进球后还要按 S 显示比分。','Press S after goals to show the score.'):t('听到回放要求时按 R。','Press R when a replay is requested.'),
  festival:t('记住临时换台和故障，安排演出时别忘了。','Remember stage changes and outages for the final schedule.'),
  flower:t('这次画 '+(l+2)+' 片粉色花瓣，交初稿后再听指令。','Draw '+(l+2)+' pink petals this time. Listen after submitting the draft.'),
  courier:t('顾客会临时改单，留意头像和声音。','Listen for order changes and watch for the face.'),
  penguin:l>=3?t('注意落冰！在冰锥下方横画一条线，挡在企鹅头顶。','Falling ice! Draw a horizontal roof below icicles and above the penguin.'):t('画桥时注意余墨，按 Z 撤销。','Watch your ink. Press Z to undo.'),
  that:advanced(selected)?t('以开口画面为基准，听完整句再决定往前还是往后。','Count from voice onset. Listen for corrections.'):t('记住开口时的照片，等轮播结束再选。','Remember the photo when speech starts. Choose after the slideshow.'),
  chorus:advanced(selected)?levelsFor('chorus')[l-1]:t('听完五个音再放烟花。','Listen for the fifth note before launching.'),
  stop:t('只在叫你停时按空格，否则持续打印。','Print continuously. Press Space only when told to stop.'),
  studio:t('搭档接手时松开鼠标，交还后保留修改。','Wait during handoff. Keep your partner’s edits.')
 };
 return tip[selected];
}
function start(){
 end();report=null;
 const [id,code,name]=title(), started=performance.now(),clean=[],events=[],run={clean};
 session=run;showTop();
 app.innerHTML='<div class="playinfo"><b>'+code+'　'+name+'</b><span>'+modeName()+' · L'+level+' · '+(role==='human'?t('人类','Human'):t('模型','Agent'))+'</span></div><div id="viewport"><div id="stage"></div></div>';
 fit();window.scrollTo(0,0);
 const root=$('#stage'),key=JSON.stringify([id,lang,level,mode,seed,mode==='survival'?streak:0]);
 // A different movement model makes earlier penguin scores incomparable.
 const scoreKey=id==='robot'?key+'-'+edition(id):advanced(id)?key+'-advanced1':id==='penguin'?key+'-ice3':id==='foley'?key+'-cue2':id==='studio'?key+'-size2':id==='flower'?key+'-'+flowerCue:key;
 const sound=audio,needsSound=['that','chorus','stop','courier','studio','festival','director','duet','foley','desk','flower','mask'].includes(id)||(id==='robot'&&level>=3);
 let voided=muted&&needsSound;
 run.mute=value=>{log('mute',{value});if(value&&needsSound)voided=true};
 if(sound)sound.resume().catch(()=>{voided=true});
 const elapsed=()=>Math.round(performance.now()-started);
 function log(type,data={}){if(session===run)events.push({ms:elapsed(),type,data})}
 function on(el,type,fn,opts){el.addEventListener(type,fn,opts);clean.push(()=>el.removeEventListener(type,fn,opts))}
 function say(clip,trim=false,when=0){
  if(session!==run)return 0;
  const raw=window.ArenaClips?.[lang]?.[clip];
  if(!raw||!sound){log('audio-missing',{clip});voided=true;return 0}
  const pcm=new Int16Array(Uint8Array.from(atob(raw),x=>x.charCodeAt(0)).buffer);
  const buffer=sound.createBuffer(1,pcm.length,24000),data=buffer.getChannelData(0);
  for(let i=0;i<data.length;i++)data[i]=pcm[i]/32768;
  const src=sound.createBufferSource();src.buffer=buffer;src.connect(output);
  let offset=0;
  if(trim){
   const first=pcm.findIndex(x=>Math.abs(x)>320);
   offset=Math.max(0,first-240)/24000;
  }
  src.start(when,offset);
  const durationMs=(buffer.duration-offset)*1000;
  log('voice',{clip,durationMs:Math.round(durationMs),trimMs:Math.round(1000*offset),audioTime:when||sound.currentTime,state:sound.state});
  return durationMs;
 }
 function frame(cb){let token;function tick(time){if(session!==run)return;token=requestAnimationFrame(tick);cb(time)}token=requestAnimationFrame(tick);clean.push(()=>cancelAnimationFrame(token))}
 function after(fn,ms){const timer=setTimeout(()=>{if(session===run)fn()},ms);clean.push(()=>clearTimeout(timer));return timer}
 function every(fn,ms){const timer=setInterval(()=>{if(session===run)fn()},ms);clean.push(()=>clearInterval(timer));return timer}
 function finish(score,metrics={},ok){
  if(session!==run)return;
  score=Math.min(1000,Math.max(0,Math.round(score)||0));
  const pass=!!(ok??(score>=700))&&!voided;
  const data={version:'0.5',edition:edition(id),id,lang,role,nickname,level,mode,seed,streak,key:scoreKey,score,metrics,pass,voided,date:new Date().toISOString(),ms:elapsed(),events};
  roundEnd(data);
 }
 on(document,'visibilitychange',()=>{if(document.hidden){voided=true;log('hidden')}});
 for(let type of ['pointerdown','pointerup','pointermove'])on(root,type,e=>{
   if(type==='pointermove'&&!e.buttons)return;
   const r=root.getBoundingClientRect();log(type,{x:Math.round(1000*(e.clientX-r.left)/r.width),y:Math.round(560*(e.clientY-r.top)/r.height)})
 });
 if(needsSound&&(!sound||muted)){
  voided=true;return finish(0,{[t('声音','Audio')]:t('请开启声音后重新开始','Turn sound on and retry')},false)
 }
 registry[id]({root,level,lang,t,advanced:advanced(id),flowerCue,sound,output,automatic:mode!=='single',foleyTiming:foleyTiming(level),rand:rnd(key),invalidate:()=>{voided=true},say,after,every,on,log,frame,finish,cleanup:fn=>clean.push(fn)});
}
function result(interrupted=false){
 clearInterval(countdown);countdown=null;
 if(audio){audio.close().catch(()=>{});audio=null;output=null}
 showTop();
 const {id,role:player,score,metrics,key,pass,voided}=report;
 const series=mode!=='single';
 const valid=rounds.filter(r=>!r.voided);
 const passed=valid.filter(r=>r.pass).length;
 const complete=!interrupted&&!voided;
 const avg=valid.length?Math.round(valid.reduce((s,r)=>s+r.score,0)/valid.length):null;
 const total=series?avg:score;
 const grade=voided?t('本轮无效，请检查页面和声音','Invalid round · Check tab and audio'):interrupted?t('测试已停止','Test stopped'):series?t('测试完成','Test complete'):pass?t('挑战成功','Cleared'):t('再试一次','Keep going');
 const runKey=series?JSON.stringify([id,lang,mode,seed,initialLevel,rounds.length,id==='robot'?edition(id):advanced(id)?'advanced1':id==='penguin'?'0.5':id==='flower'?flowerCue:'0.4']):key;
 const records=read('best',{}),best=records[runKey]??{};
 if(complete){
  const plan=modeName()+' · L'+initialLevel+(level!==initialLevel?'–'+level:'');
  const rec={id,role:player,name:report.nickname,plan,score:total,date:report.date,
   version:report.version,lang:report.lang,edition:report.edition,mode:report.mode,seed:report.seed,
   initialLevel,level:report.level,roundCount:rounds.length};
  write('history',[rec,...read('history',[])].slice(0,150));
  best[player]=Math.max(total,best[player]??0);records[runKey]=best;write('best',records)}
 const details=m=>Object.entries(m).map(([k,v])=>'<div class="metric"><span>'+esc(k)+'</span><b>'+esc(v)+'</b></div>').join('');
 const table=rounds.map((r,i)=>'<details><summary><span>L'+r.level+'　'+(r.voided?t('无效','Invalid'):r.pass?t('通过','Passed'):t('未通过','Not passed'))+'</span><b>'+(r.voided?'—':r.score)+'</b></summary>'+details(r.metrics)+'</details>').join('');
 app.innerHTML='<section class="result" style="--a:'+hues[title()[1][0]]+'"><div class="eyebrow">'+title()[2]+' · '+modeName()+'</div><h2>'+grade+'</h2><div class="big">'+(total??'—')+' <small>/ 1000 '+(series?t('平均分','average'):'')+'</small></div>'+
 (series?'<p class="hint">'+t('通过 '+passed+' / '+valid.length+' 个有效回合 · 点各级查看详情',passed+' / '+valid.length+' valid rounds passed · Expand for details')+'</p><div class="levels">'+table+'</div>':details(metrics))+
 '<div class="facts">'+['human','agent'].map(p=>'<div>'+(player===p?'● ':'')+(p==='human'?t('人类最佳','Human best'):t('模型最佳','Agent best'))+'<strong>'+(best[p]??'—')+'</strong></div>').join('')+'</div><div class="actions">'+(!series&&pass&&level<5?btn('next',t('下一关','Next level'),'primary'):'')+btn('retry',series?t('重新测试','Run again'):t('再来一局','Retry'),!series&&pass&&level<5?'':'primary')+btn('back',t('返回','Back'))+'</div><div class="line"><small>'+t('同题组 · 本机记录','Same set · Local scores')+'</small><button id="download">'+t('导出记录','Save log')+' ↓</button></div></section>';
 if(id==='flower'){
  if(series)app.querySelectorAll('.levels summary').forEach((el,i)=>showFlower(el,rounds[i],t));
  else showFlower($('.result .big'),report,t);
 }
 $('#retry').onclick=begin;
 if($('#next'))$('#next').onclick=()=>{stopSequence();level++;begin()};
 $('#back').onclick=intro;
 $('#download').onclick=()=>download(series?{version:'0.5',edition:edition(id),id,lang,role,nickname,mode,seed,initialLevel,complete,passed,valid:valid.length,average:avg,rounds}:report);
 window.scrollTo(0,0)
}
$('#gear').onclick=settings;
$('#lang').onclick=()=>{lang=t('en','zh');write('lang',lang);if(qs.has('lang')){qs.set('lang',lang);try{history.replaceState(null,'','?'+qs+location.hash)}catch{}}selected?intro():home()};
$('#exit').onclick=()=>{
 if(!rounds.length)return intro();
 end();report=rounds[rounds.length-1];result(true);
};
$('#home').onclick=()=>{group='';if(location.hash)location.hash='';else home()};
window.addEventListener('message',e=>{
 if(!$('#cupGame')||e.source!==$('#cupGame').contentWindow||!e.data?.fromCup)return;
 lang=e.data.lang==='en'?'en':'zh';write('lang',lang);location.hash='';
});
window.addEventListener('resize',fit);window.addEventListener('hashchange',navigate);
return {robotBackend,open:navigate,register(id,f){registry[id]=f}};
})();
