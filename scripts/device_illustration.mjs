// ArkDock's original, stylized device illustrations. Colors are illustrative,
// not a claim about a device's actual finish or exact product dimensions.
const palettes = [
  ["#333F60", "#8CC2F4", "#1F4372"], ["#1C5F58", "#8CE5CB", "#287D81"],
  ["#5B405F", "#DBBDF2", "#71508C"], ["#734A41", "#F5C3A2", "#A55060"],
  ["#3E4B57", "#C1D2DE", "#4A71A0"], ["#544A33", "#E2D5A0", "#887349"],
  ["#672D48", "#F1B1C0", "#9E4C71"], ["#3B466F", "#ADB8FB", "#596ACB"],
];
const f = (n) => Number(n.toFixed(2));
const xml = (s) => String(s).replace(/[<>&"']/g, c =>
  ({ "<":"&lt;", ">":"&gt;", "&":"&amp;", '"':"&quot;", "'":"&apos;" })[c]);
const rect = (x,y,w,h,r,fill,stroke) => `<rect x="${f(x)}" y="${f(y)}" width="${f(w)}" height="${f(h)}" rx="${f(r)}" fill="${fill}"${stroke ? ` stroke="${stroke}"` : ""}/>`;
const circle = (x,y,r,fill,stroke) => `<circle cx="${f(x)}" cy="${f(y)}" r="${f(r)}" fill="${fill}"${stroke ? ` stroke="${stroke}"` : ""}/>`;
const path = (d, fill, stroke) => `<path d="${d}" fill="${fill}"${stroke ? ` stroke="${stroke}"` : ""}/>`;

function cameraModule(kind, x, y, scale=1) {
  const island = "url(#island)";
  let shape, points;
  if (kind === "pura-view-bar" || kind === "pura-max-bar" || kind === "pura-flip-bar") {
    // The Pura X family uses a pill, but the cover display and hinge differ by model.
    const arrangement = kind === "pura-view-bar" ? "pura-x-view-horizontal" :
      kind === "pura-max-bar" ? "pura-x-max-horizontal" : "pura-x-flip-horizontal";
    const lens = (cx, r, iris) => circle(cx, 9, r, "#10192a", "#697b8d") +
      (iris === "square" ? rect(cx-2.45, 6.55, 4.9, 4.9, .9, "#5b7c97") :
        circle(cx-.45, 8.7, r*.42, "#5b7c97"));
    return `<g data-camera="${arrangement}" transform="translate(${f(x)} ${f(y)}) scale(${f(scale)})">` +
      rect(0,0,59,18,9,"url(#body)","#f0abb6") +
      rect(1.9,2,55.2,14,7,island,"#73516a") +
      lens(10,5.2,"round") + lens(23.6,4.4,"round") +
      circle(32.3,9,1.05,"#87a5b4") + lens(42.2,4.45,kind === "pura-flip-bar" ? "round" : "square") +
      circle(51.9,9,1.85,"#f6deb4") + "</g>";
  }
  switch (kind) {
    case "none": return "";
    case "round": case "fold-ring":
      shape = circle(16,16,15,island,"#adc5d0");
      points = [[10,11],[22,11],[13,23]]; break;
    case "mate-x8-ring":
      shape = circle(16,16,15.3,island,"#bcc2d9") + rect(15.35,9,1.3,14,.65,"#c8afd7");
      points = [[8,10],[24,10],[8,22],[24,22]];
      break;
    case "hex":
      shape = path("M8 2H24L32 16L24 30H8L0 16Z",island,"#a7b9ca");
      points = [[10,11],[22,11],[13,23]]; break;
    case "octagon":
      shape = path("M7 1H25L31 7V25L25 31H7L1 25V7Z",island,"#a7b9ca");
      points = [[9,9],[23,9],[9,23],[23,23]]; break;
    case "triangle":
      // Pura-family assembly points inward from the upper left, with a large
      // inward lens and two separate lenses on the long, left side.
      shape = path("M11 1Q19 0 29 8L39 17Q42 22 37 28L21 39Q14 43 9 41Q1 38 1 29V10Q1 3 11 1Z",island,"#bdcfdf");
      return `<g transform="translate(${f(x)} ${f(y)}) scale(${f(scale)})">` + shape +
        circle(11.5,10,7.1,"#132136","#b0b8cd") + circle(11,9,2.1,"#8dc9ef") +
        circle(11.5,31.8,6.85,"#132136","#b0b8cd") + circle(11,31,2,"#8dc9ef") +
        circle(28.2,20.4,9,"#132136","#b0b8cd") + rect(25.3,17.5,5.7,5.7,1,"#8dc9ef") +
        rect(5.6,18.4,2.6,5.1,1.2,"#e3cfa2") + "</g>";
    case "mate-ring-3":
    case "mate-ring-4":
      shape = circle(16,16,15.3,island,"#b6c3d0") +
        circle(16,16,5.65,"url(#body)","#c9d5e3") + rect(14,3.8,4,1.5,.7,"#f1debc");
      points = kind === "mate-ring-3" ? [[6.5,16],[25.5,16],[16,26]] :
        [[8.3,12],[23.7,12],[8.3,22],[23.7,22]];
      break;
    case "nova14-ultra":
      shape = rect(0,0,26,38,12,"url(#body)","#bccadd") +
        circle(13,23,12.1,island,"#a5b8cc") + circle(13,6.2,1.6,"#fae4b8");
      points = [[7,18],[18,18],[8,28],[18,28]];
      break;
    case "nova16-double":
      shape = rect(0,1,51,25,9,"url(#body)","#b6c6d6") +
        circle(13.3,13.5,10.3,island,"#abc0d5") + circle(37.7,13.5,10.3,island,"#abc0d5") +
        circle(41.4,13.5,2,"#f4deaa");
      points = [[13.2,7],[8.2,17.9],[18.7,17.9],[34,13.6]];
      break;
    case "pill": case "dual":
      shape = rect(1,0,14,30,7,island,"#a3bacd");
      points = [[8,8],[8,22]]; break;
    case "bar":
      shape = rect(0,1,41,15,6,island,"#91a6bf");
      points = [[9,8],[22,8],[34,8]]; break;
    case "letterbox":
      shape = rect(1,0,37,24,6,island,"#a6bacd");
      points = [[9,8],[9,18],[24,12]]; break;
    case "dual-screen":
      shape = circle(15,13,13,island,"#adc5d0") + circle(15,41,13,island,"#adc5d0") +
        circle(15,41,9,"url(#screen)");
      points = [[10,10],[21,10],[15,19]]; break;
    case "rect-cover":
      shape = rect(0,0,42,22,5,island,"#a4b5bf") + rect(18,3,21,16,4,"url(#screen)");
      points = [[8,6],[8,16]]; break;
    case "rect":
      shape = rect(0,0,22,30,5,island,"#adc1d0");
      points = [[9,6],[9,15],[9,24]]; break;
    default:
      shape = rect(0,0,28,28,6,island,"#adc1d0");
      points = kind === "quad" ? [[7,7],[21,7],[7,21],[21,21]] : [[8,8],[20,8],[8,20]];
  }
  return `<g transform="translate(${f(x)} ${f(y)}) scale(${f(scale)})">${shape}${points.map(([a,b]) =>
    circle(a,b,kind.startsWith("mate-ring") || kind === "nova16-double" ? 2.5 : 4.4,"#0c1628","#7894ac") +
    circle(a-.6,b-.6,kind.startsWith("mate-ring") || kind === "nova16-double" ? .8 : 1.45,"#8dc9ef")).join("")}</g>`;
}

function front(x,y,w,h,{ radius=9, cutout="dot", framed=true, wave=0 }={}) {
  const b=framed?3:2, sx=x+b, sy=y+b, sw=w-2*b, sh=h-2*b;
  return rect(x,y,w,h,radius,"url(#edge)","#7994ae") +
    rect(sx,sy,sw,sh,Math.max(3,radius-2),"url(#screen)") +
    path(`M${f(sx+2)} ${f(sy+0.75*sh)} Q${f(sx+0.46*sw)} ${f(sy+(0.78-wave)*sh)} ${f(sx+sw-2)} ${f(sy+(0.19+wave)*sh)} V${f(sy+0.63*sh)} Q${f(sx+0.40*sw)} ${f(sy+0.93*sh)} ${f(sx+2)} ${f(sy+0.86*sh)}Z`,"url(#glint)") +
    (cutout==="none" ? "" : cutout==="pill" ? rect(x+w/2-7,y+b+2,14,3,1.5,"#142137") :
      circle(x+w/2,y+b+3,1.65,"#13223a"));
}

function back(x,y,w,h,r,kind,{ cameraScale=1, band=false }={}) {
  const centered = ["round","fold-ring","hex","octagon","mate-x8-ring","mate-ring-3","mate-ring-4","nova16-double"].includes(kind);
  const moduleW = kind === "nova16-double" ? 51 : ["bar","rect-cover","letterbox"].includes(kind) ? 42 : centered ? 32 : 28;
  const cx = centered ? x+(w-moduleW*cameraScale)/2 : x+5;
  return rect(x,y,w,h,r,"url(#body)","#7994ae") +
    rect(x+2,y+5,1.45,Math.max(4,h-11),0.7,"#afc8db") +
    (band ? path(`M${x+4} ${y+h*.7} Q${x+w*.65} ${y+h*.49} ${x+w-4} ${y+h*.52}V${y+h-8}H${x+4}Z`,"url(#glint)"):"") +
    cameraModule(kind,cx,y+7,cameraScale);
}

function fold(x,y,w,h,panels,cutout,wave) {
  let art=front(x,y,w,h,{radius:9,cutout,wave});
  for(let i=1;i<panels;i++) {
    const hinge=x+w*i/panels;
    art += rect(hinge-2,y+3,4,h-6,2,"url(#hinge)");
  }
  return art;
}

function laptop(wave) {
  return front(27,19,126,86,{radius:8,wave}) +
    path("M27 106H153L173 121Q172 125 165 126H16Q8 124 7 121Z","url(#body)","#7894b2") +
    path("M36 109H145L157 118H23Z","#20364d") +
    path("M40 111H141L144 113H37ZM35 115H146L148 116H33Z","#597794") +
    rect(75,119,30,4,2,"#a6bfd6");
}

function watch(square, v) {
  const strap = rect(65-v/2,8,50+v,124,13,"url(#body)","#7994ae") +
    rect(78,112,24,3,1.5,"url(#island)") + rect(78,120,24,3,1.5,"url(#island)");
  const shell = square ? rect(53,36,74,70,16,"url(#edge)","#9ab4c9") :
    circle(90,71,39,"url(#edge)","#9ab4c9");
  const face = square ? rect(57,40,66,62,13,"url(#screen)") :
    circle(90,71,34,"url(#screen)","#9ab4c9");
  return strap+shell+face+rect(128,57,5,12,2,"url(#island)","#9ab4c9") +
    path("M89 53V72H91L104 83L106 81L93 70V53Z","#e7f4fc") +
    circle(91,71,3.1,"#e7f4fc") + path("M87 45H93V49H87ZM87 94H93V98H87ZM66 68H70V74H66ZM112 68H116V74H112Z","#8dc7ee");
}

function generic(isEmulator,wave) {
  const device=front(56,9,68,121,{radius:12,cutout:"none",wave});
  return device + (isEmulator
    ? rect(68,48,44,33,5,"#233750","#b8d4ee") + path("M75 55L83 61L75 67L77 69L88 61L77 53ZM89 68H104V71H89Z","#d1e8ff")
    : rect(79,56,22,4,2,"#d4e6fa") + rect(79,66,16,4,2,"#b1d1f0"));
}

const hash = (s) => Array.from(String(s)).reduce((h,c) => Math.imul(h ^ c.codePointAt(0), 16777619) >>> 0,2166136261);

export function renderDeviceSvg({id, name, form, camera="none", palette, seed, edition=""}) {
  const signature=hash(id || name || form);
  const v=Number.isInteger(seed) ? (seed ^ signature) >>> 0 : signature;
  const index=Number.isInteger(palette) ? ((palette % palettes.length)+palettes.length)%palettes.length : v % palettes.length;
  const [body,light,deep]=palettes[index];
  const radius=7+(v%11)*0.31, w=56+(v%17)*0.44, wave=((v>>>8)%23)/100;
  const cutout="dot", band=Boolean(edition);
  const art = (() => {
    switch(form) {
      case "wide-phone":
        if (camera === "pura-view-bar") {
          return rect(16,20,65,108,radius,"url(#body)","#d57891") +
            rect(17.8,22,61.4,104,.87*radius,"none","#a9657f") +
            path("M18 53H79V61H18Z","url(#glint)") +
            cameraModule(camera,20.2,29.3,.96) +
            front(90,13,66,109,{radius,cutout,wave});
        }
        return back(24,23,70,105,radius,camera,{band,cameraScale:1.22}) +
          front(82,13,72,115,{radius,cutout,wave});
      case "phone": return back(36,18,w,111,radius,camera,{band,cameraScale:1.13}) + front(86,9,w,117,{radius,cutout,wave});
      case "tablet": return back(25,30,113,88,radius,camera,{band,cameraScale:.83}) + front(49,23,111,92,{radius,wave});
      case "wide-book-fold": return rect(14,26,58,86,radius,"url(#body)","#7994ae") +
        cameraModule(camera,17.9,32,.85) + fold(76,34,99,72,2,"dot",wave);
      case "wide-flip": return rect(15,42,63,69,radius,"url(#body)","#7994ae") +
        cameraModule(camera,20,47,.9) +
        rect(20,68,53,38,5,"url(#island)","#8fa1bd") +
        rect(22,70,49,34,4,"url(#screen)") +
        path("M23 98Q44 82 69 82V101H23Z","url(#glint)") +
        front(88,12,75,114,{radius,cutout,wave}) + rect(91,67,69,3,1.5,"url(#hinge)");
      case "book-fold": return back(15,20,w,110,radius,camera,{band}) + fold(58,13,108,116,2,"dot",wave);
      case "flip": return back(31,42,69,78,radius,camera,{band,cameraScale:1.22}) + fold(91,10,w,113,1,"dot",wave) +
        rect(94,63,Math.round(w)-6,3,1.5,"url(#hinge)");
      case "trifold": return back(6,21,50,110,radius,camera,{band}) + fold(43,14,128,117,3,"dot",wave);
      case "laptop": return laptop(wave);
      case "pc-fold": return fold(25,11,130,111,2,"none",wave) +
        path("M25 123H155L165 128H15Z","url(#body)","#7994ae");
      case "watch-round": return watch(false,v%8);
      case "watch-square": return watch(true,v%8);
      default: return generic(form==="emulator",wave);
    }
  })();
  return `<svg xmlns="http://www.w3.org/2000/svg" width="180" height="140" viewBox="0 0 180 140"><title>${xml(name || "ArkDock device")}</title><defs>
  <linearGradient id="body" x1="0" y1="0" x2="1" y2="1"><stop stop-color="${body}"/><stop offset=".52" stop-color="${deep}"/><stop offset="1" stop-color="${body}"/></linearGradient>
  <linearGradient id="edge" x1="0" y1="0" x2="1" y2="1"><stop stop-color="${body}"/><stop offset=".28" stop-color="#172132"/><stop offset="1" stop-color="#0e1827"/></linearGradient>
  <linearGradient id="screen" x1="0" y1="1" x2="1" y2="0"><stop stop-color="#192843"/><stop offset="${f(.4 + wave)}" stop-color="${deep}"/><stop offset="1" stop-color="${light}"/></linearGradient>
  <linearGradient id="glint" x1="0" y1="1" x2="1" y2="0"><stop stop-color="${light}" stop-opacity=".2"/><stop offset="1" stop-color="${light}" stop-opacity=".85"/></linearGradient>
  <linearGradient id="hinge"><stop stop-color="#182c49" stop-opacity=".15"/><stop offset=".5" stop-color="#0e2037" stop-opacity=".58"/><stop offset="1" stop-color="#e4f0ff" stop-opacity=".23"/></linearGradient>
  <linearGradient id="island" x1="0" y1="0" x2="1" y2="1"><stop stop-color="#39506a"/><stop offset="1" stop-color="#141d2a"/></linearGradient>
  </defs><ellipse cx="90" cy="133" rx="69" ry="3.6" fill="#435878" fill-opacity=".19"/>${art}</svg>\n`;
}
