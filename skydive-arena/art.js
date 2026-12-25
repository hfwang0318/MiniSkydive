// Small vector covers, with independent gradient IDs so cards can share a page.
function art(id){
 const palettes={cups:['10434a','1f8369'],penguin:['34409e','75ede4'],that:['54246a','f38b91'],chorus:['25105d','9655be'],foley:['5a2c4a','ea7656'],stop:['254779','708dfb'],flower:['683964','b76782'],studio:['5d328c','d993de'],courier:['1b5858','94c968'],festival:['23326a','f59263'],duet:['322267','826bf7'],robot:['14365b','3266a3'],mask:['0b3950','279984'],desk:['194063','449894'],director:['143849','208c81']};
 const [a,b]=palettes[id],black='#14233e',white='#fff9ea',yellow='#ffce5c',pink='#ff728b',mint='#83f5cd',blue='#72d7ff';
 const r=(x,y,w,h,c,rad=0)=>`<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${rad}" fill="${c}"/>`;
 const o=(x,y,z,c)=>`<circle cx="${x}" cy="${y}" r="${z}" fill="${c}"/>`;
 const p=(d,c,s='none',w=3)=>`<path d="${d}" fill="${c}" stroke="${s}" stroke-width="${w}" stroke-linecap="round" stroke-linejoin="round"/>`;
 const line=(d,s=white,w=3)=>p(d,'none',s,w);
 const g=(args,items)=>'<g transform="'+args+'">'+items+'</g>';
 const rep=(n,f)=>Array.from({length:n},(_,i)=>f(i)).join('');
 const star=(x,y,k=1,c=white)=>g('translate('+x+' '+y+') scale('+k+')',p('M0-11Q1-1 10 0Q1 1 0 11Q-1 1-10 0Q-1-1 0-11',c));
 const note=(x,y,z,c)=>g('translate('+x+' '+y+') rotate('+z+')',o(0,0,9,c)+line('M7 0V-33L22 -29',c,6));
 const photo=(x,y,z,sky,land)=>g('translate('+x+' '+y+') rotate('+z+')',r(-44,-50,88,102,white,5)+r(-37,-43,74,74,sky)+o(15,-23,11,yellow)+p('M-37 6L-13-19L9 5 21-3 37 13V31H-37Z',land));
 const flash=(x,y,color)=>rep(15,i=>g('translate('+x+' '+y+') rotate('+(i*24)+')',line('M0-13L0-'+(i%2?32:39),color,3)+o(0,-45,1.8,white)))+star(x,y,.9,yellow);
 let v='';
 switch(id){
 case 'cups':
 v='<ellipse cx="180" cy="159" rx="144" ry="23" fill="#071f315e"/>'+[0,1,2].map(i=>g('translate('+(84+i*96)+' '+(i===1?20:66)+')',p('M-27 8Q0-1 27 8L40 87Q0 98-40 87Z','#f54250')+p('M8 5L27 8 40 87 13 91Z','#bf2946')+line('M-18 16L-25 67','#ff9283',8)+line('M-40 86Q0 94 40 86','#ff7a6d',6)+p('M-27 8Q0-2 27 8Q0 19-27 8','#ffafa1'))).join('')+o(180,144,16,'#c9dcff')+o(177,140,12,'white')+star(150,130,.8)+star(219,46,.65,yellow);break;
 case 'penguin':
 v=o(260,49,29,'#ffffcd')+p('M0 130L69 53L121 113 199 32 306 129 360 68V204H0Z','#5c8dc3')+p('M163 68L199 32 242 72 206 60 195 72 186 55Z','#caebff')+r(0,152,360,52,'#2454aa')+p('M0 124H126L90 204H0M268 134H360V204H302','#69cce3')+line('M0 124H126M268 134H360',white,10)+line('M121 124Q206 86 271 134',yellow,6)+g('translate(100 90) rotate(8)',r(-24,-31,49,62,black,24)+r(-15,-15,36,44,white,17)+o(11,-7,3,black)+p('M19-5L34 2 18 6','#ff9747')+p('M-25 1Q-44 30-12 13',black)+r(-23,27,20,7,yellow,4)+r(6,26,20,7,yellow,4))+g('translate(224 102) rotate(40)',r(-6,-47,12,49,yellow,3)+p('M-6 0L0 12 6 0',white)+r(-6,-47,12,8,pink,2))+star(60,54,.7);break;
 case 'that':v=photo(109,117,-19,'#9791ff','#4c3f93')+photo(250,117,17,'#79ede0','#366c81')+photo(181,94,-4,'#ff9994','#9d4482')+o(224,138,21,'#f4386b')+p('M224 150C198 131 222 123 224 133C230 122 250 132 224 150',white)+star(125,44);break;
 case 'chorus':v=flash(110,91,pink)+flash(237,74,mint)+flash(276,138,yellow)+note(170,145,-12,white)+note(200,139,-12,white)+line('M169 110L199 104',white,6)+rep(40,i=>r(i*9,195-13*(1+Math.sin(i*.8)),5,42,'#f6b8ff80',3));break;
 case 'foley':v=rep(38,i=>{let h=10+Math.pow(Math.cos(i*.52),2)*35;return r(8+i*9,117-h/2,4,h,'#ffdd9d99',2)})+g('rotate(-8 180 105)',r(112,88,136,77,black,10)+r(112,80,136,22,'#1f2535',4)+g('rotate(-16 112 82)',r(112,60,136,22,black,4)+rep(5,i=>p('M'+(115+i*26)+' 80l12-18h13l-12 18',white)))+rep(5,i=>p('M'+(115+i*26)+' 82l12 18h13l-12-18',white))+p('M171 113V150L200 131',yellow))+star(91,69)+note(276,86,12,mint);break;
 case 'stop':v=rep(24,i=>{let h=15+62*Math.pow(Math.sin(i*.53),2);return r(25+i*13.2,104-h/2,6,h,'#9adff7aa',3)})+r(119,43,122,122,'#132950',42)+r(124,38,112,112,'#ff6561',36)+r(159,73,42,42,white,8)+star(242,43,.7);break;
 case 'studio':v=photo(161,108,-14,blue,'#3367c2')+g('rotate(14 202 110)',r(158,47,93,125,'#261b5f',6)+o(202,87,27,'#ff885d')+line('M171 125H235M171 136H217',white,5)+line('M171 153H193',pink,5)+p('M193 105L214 61 208 89 225 83 206 115',yellow))+p('M239 114L285 140 261 144 247 162Z',mint,white,2)+star(95,70,.9,yellow);break;
 case 'flower':
 v=g('rotate(-7 177 104)',r(108,23,132,164,'#48284a',12)+r(108,17,132,164,white,12)+line('M174 83Q165 138 177 167','#258960',6)+p('M171 146Q143 145 139 123Q163 122 171 146M171 131Q172 108 205 111Q198 133 171 131','#3ca774')+rep(5,i=>g('rotate('+(72*i)+' 174 79)',p('M170 74C135 37 191 14 189 50Q186 68 178 77Z',i===1?'#448aff':'#f15c8a')))+o(174,79,14,yellow)+o(171,75,5,'#ffe9a9'))+
 g('translate(220 77) rotate(37)',r(-10,-68,20,64,blue,4)+r(-10,-15,20,9,'#3474f4')+p('M-10 -4L0 15 10-4Z','#ffdaaa')+p('M-4 8L0 15 4 8Z','#2345c1'))+star(79,105,.85)+star(267,121,1,yellow);break;
 case 'courier':v=line('M40 141Q30 91 78 113T183 77T298 85',white,3).replace('<path','<path stroke-dasharray="6 9"')+p('M117 77L178 52 240 77 180 103Z','#ffe496')+p('M117 77V148L180 175V103Z','#ffb352')+p('M180 103V175L240 147V77Z','#e8803c')+p('M142 67L160 59 220 85V110L203 118V93Z',white)+r(130,111,33,19,white,3)+line('M136 118h18M136 124h9',black,2)+p('M273 92Q228 46 273 36Q319 46 273 92',pink)+o(273,55,9,white)+star(96,76);break;
 case 'festival':v=o(180,101,65,'#ffb763')+p('M87 35L121 155H194ZM270 24L143 165H235Z','#fff6ad64')+line('M89 167V67H271V167',black,7)+rep(7,i=>r(103+i*24,70,12,8,white,4))+r(118,95,125,76,'#653683',7)+note(164,146,-12,mint)+note(197,139,-12,mint)+line('M163 111L196 105',mint,5)+rep(24,i=>o(8+i*15,175+10*Math.cos(i*2),12,black)+r(i*15-6,180+10*Math.cos(i*2),29,45,black,8))+star(56,104,.7)+star(302,65);break;
 case 'duet':v=g('rotate(-10 180 100)',r(69,70,222,95,black,9)+rep(10,i=>r(76+i*21,78,19,79,i===3?mint:i===7?pink:white,3))+[1,2,4,5,6,8,9].map(i=>r(69+i*21,77,12,47,black,3)).join(''))+note(108,67,-18,mint)+note(184,50,10,yellow)+star(267,39,.7);break;
 case 'robot':{
 const joint=(x,y,radius)=>o(x,y,radius,'#a9c8ea')+o(x,y,radius-3,'#f5fbff')+o(x,y,radius*.62,black)+o(x,y,radius*.31,'#52d8ed');
 const link=d=>line(d,'#9ab9d9',31)+line(d,'#f3faff',24)+line(d,'#d1e1f7',9);
 const cube=(x,y,c,b)=>g('translate('+x+' '+y+')',p('M0 0L18-8 36 0V26L18 34 0 26Z',c)+p('M18 8L36 0V26L18 34Z',b)+p('M0 0L18-8 36 0 18 8Z','#fff6'));
 v=r(36,159,284,19,'#0b1a33',9)+r(41,155,276,16,'#587392',8)+rep(16,i=>o(52+17*i,163,4,'#152842'))+
 r(55,139,88,16,black,6)+p('M65 139L73 116H122L131 139Z','#d4e5f8')+r(74,109,46,12,black,5)+
 link('M97 105L139 49')+link('M139 49L226 67')+joint(97,105,21)+joint(139,49,19)+joint(226,67,15)+
 r(212,80,28,14,black,5)+r(220,86,12,10,'#a3b9d7')+r(197,94,58,10,'#eef6fc',4)+
 cube(208,116,'#ff755f','#dd4150')+line('M202 102V123H207M250 102V123H245','#19273e',8)+
 cube(268,121,'#63e6b9','#23b993')+cube(154,121,'#ffdb7a','#efa839')+star(270,54,.86,mint)+star(62,81,.73);
 break;
 }
 case 'mask':
 v=g('rotate(-8 175 105)',r(74,42,202,126,black,14)+r(81,49,188,112,'#e9f5ff',9)+r(92,59,55,19,'#ec4066',8)+o(104,68,4,white)+line('M114 68H135',white,3)+o(124,116,24,'#9384d8')+o(124,108,9,white)+p('M109 130Q124 106 139 130Q124 145 109 130',white)+line('M163 97H243M163 113H213','#9aa7c1',6))+
 g('translate(148 94) rotate(7)',r(-4,-4,134,62,yellow,5)+rep(21,i=>r((i%7)*18,Math.floor(i/7)*18,18,18,['#576288','#353953','#6778a3','#202741'][(i+Math.floor(i/4))%4])))+p('M232 119L268 146 249 149 242 167Z',white,black,3)+star(290,62,.8,mint)+star(65,117,.8);break;
 case 'desk':v=g('rotate(-7 167 102)',r(92,41,153,122,black,10)+r(92,35,153,120,white,10)+r(92,35,153,25,'#18a780',8)+rep(4,i=>r(104,70+i*21,129,2,'#cfdfdb'))+rep(3,i=>r(135+i*36,64,2,84,'#cfdfdb'))+r(136,91,35,21,mint)+line('M110 122L139 101L166 110L217 71','#188967',5))+o(253,130,39,black)+o(253,126,36,yellow)+rep(7,i=>{const h=[8,16,30,21,36,13,6][i];return r(230+7*i,126-h/2,4,h,black,2)})+star(71,85,.9,mint)+star(275,51,.7);break;
 case 'director':v=r(73,43,214,126,black,14)+r(82,52,196,108,'#33a679',7)+rep(5,i=>r(86+38*i,52,18,108,'#67d79050'))+line('M180 54V158M82 77H113V135H82M278 77H247V135H278','#d6fff4',2)+'<circle cx="180" cy="106" r="27" fill="none" stroke="white" stroke-width="2"/>'+o(155,84,8,yellow)+o(192,111,8,pink)+o(207,71,8,pink)+o(214,128,6,white)+r(243,34,48,26,'#ff536d',8)+o(267,47,6,white)+p('M145 167H213L223 179H135Z',black);break;
 }
 return `<svg viewBox="0 0 360 204" aria-hidden="true"><defs><linearGradient id="c${id}" x2="0.3" y2="1"><stop stop-color="#${a}"/><stop offset="1" stop-color="#${b}"/></linearGradient></defs>${r(0,0,360,204,'url(#c'+id+')')}${o(180,103,132,'#ffffff08')}${o(180,103,100,'#ffffff0a')}${rep(12,i=>o((i*143+92)%360,(i*73+19)%197,1+i%2,'#ffffff55'))}${v}</svg>`;
}
