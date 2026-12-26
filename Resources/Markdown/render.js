// Mochi's Markdown page. Mochi calls mochi.* through callAsyncJavaScript; the page itself never fetches
// anything from the network (see "Web images") and runs no timers (one 400 ms cap while KaTeX's fonts load, then nothing).
(function () {
  "use strict";
  var md = window.markdownit({
    html: true, linkify: true, typographer: false,
    highlight: function (code, lang) {
      lang = (lang || "").trim().split(/\s+/)[0].toLowerCase();
      if (lang && window.hljs && hljs.getLanguage(lang)) {
        try { return hljs.highlight(code, { language: lang, ignoreIllegals: true }).value; } catch (e) {}
      }
      return "";
    }
  });
  if (window.markdownitTaskLists) md.use(window.markdownitTaskLists, { enabled: false, label: true });

  // This page's own folder, before the <base> below points relative URLs at the document's folder.
  var here = new URL(".", document.currentScript.src).href;

  // ---- Math (I1): $…$, $$…$$, \(…\), \[…\] and \begin{equation|align|…} blocks, drawn by KaTeX.
  // KaTeX (katex/, about 0.6 MB with fonts) loads only when a document has math. The rules follow the
  // rendered-answer relevance rule: "$5 and $10" or "$PATH" are not math (an opening $ needs a non-space
  // after it, a closing $ a non-space before it and no digit or letter after it).
  var katexLoading = null, needsKatex = false;

  function loadKatex() {
    if (window.katex) return Promise.resolve();
    if (katexLoading) return katexLoading;
    katexLoading = new Promise(function (resolve) {
      var css = document.createElement("link");
      css.rel = "stylesheet";
      css.href = here + "katex/katex.min.css";
      document.head.appendChild(css);
      var js = document.createElement("script");
      js.src = here + "katex/katex.min.js";
      var cssDone = new Promise(function (r) { css.onload = r; css.onerror = r; });
      js.onload = function () { cssDone.then(resolve); };
      js.onerror = function () { resolve(); };   // no KaTeX: math stays as source
      document.head.appendChild(js);
    });
    return katexLoading;
  }

  function texToHTML(src, display) {
    if (!window.katex) {
      needsKatex = true;
      return '<code class="math-source">' + md.utils.escapeHtml(src) + "</code>";
    }
    try {
      return katex.renderToString(src, { displayMode: display, throwOnError: false, strict: "ignore", trust: false,
                                         output: "htmlAndMathml", maxExpand: 1000, maxSize: 40 });
    } catch (e) {
      return '<code class="math-source">' + md.utils.escapeHtml(src) + "</code>";
    }
  }

  function isWord(c) { return !!c && /[\p{L}\p{N}_]/u.test(c); }
  function isSpace(c) { return c === " " || c === "\t" || c === "\n"; }

  function mathInline(state, silent) {
    var s = state.src, pos = state.pos, max = state.posMax, ch = s.charAt(pos);
    var open, close, display = false, start, end;
    if (ch === "\\" && (s.charAt(pos + 1) === "(" || s.charAt(pos + 1) === "[")) {
      display = s.charAt(pos + 1) === "[";
      close = display ? "\\]" : "\\)";
      start = pos + 2;
      end = s.indexOf(close, start);
      if (end < 0 || end + 2 > max || end === start) return false;
      if (!silent) {
        var t0 = state.push(display ? "math_display_inline" : "math_inline", "math", 0);
        t0.content = s.slice(start, end);
      }
      state.pos = end + 2;
      return true;
    }
    if (ch !== "$") return false;
    var prev = pos > 0 ? s.charAt(pos - 1) : "";
    if (prev === "\\") return false;
    if (s.charAt(pos + 1) === "$") {
      start = pos + 2;
      end = s.indexOf("$$", start);
      if (end < 0 || end + 2 > max || end === start) return false;
      if (!silent) {
        var t1 = state.push("math_display_inline", "math", 0);
        t1.content = s.slice(start, end);
      }
      state.pos = end + 2;
      return true;
    }
    if (isWord(prev) || isSpace(s.charAt(pos + 1)) || pos + 1 >= max) return false;
    start = pos + 1;
    for (end = start; end < max && end - start <= 400; end++) {
      var c = s.charAt(end);
      if (c === "\n" && s.charAt(end + 1) === "\n") return false;
      if (c === "\\") { end++; continue; }
      if (c !== "$") continue;
      if (isSpace(s.charAt(end - 1)) || isWord(s.charAt(end + 1)) || s.charAt(end + 1) === "$") return false;
      if (end === start) return false;
      if (!silent) {
        var t2 = state.push("math_inline", "math", 0);
        t2.content = s.slice(start, end);
      }
      state.pos = end + 1;
      return true;
    }
    return false;
  }

  var ENV = /^\\begin\{(equation\*?|align\*?|aligned|gather\*?|multline\*?|matrix|pmatrix|bmatrix|vmatrix|cases)\}/;

  function mathBlock(state, startLine, endLine, silent) {
    var pos = state.bMarks[startLine] + state.tShift[startLine], max = state.eMarks[startLine];
    if (state.sCount[startLine] - state.blkIndent >= 4) return false;
    var first = state.src.slice(pos, max), open, close, env = null;
    if (first.slice(0, 2) === "$$") { open = "$$"; close = "$$"; }
    else if (first.slice(0, 2) === "\\[") { open = "\\["; close = "\\]"; }
    else if ((env = ENV.exec(first))) { open = ""; close = "\\end{" + env[1] + "}"; }
    else return false;
    var rest = first.slice(open.length), body = [], line = startLine, found = false, at;
    at = rest.indexOf(close);
    if (at >= 0 && !env && rest.slice(at + close.length).trim() !== "") return false;   // "$$x$$ and more": inline
    if (at >= 0) {
      body.push(env ? first.slice(0, open.length + at + close.length) : rest.slice(0, at));
      found = true;
    } else {
      body.push(env ? first : rest);
      for (line = startLine + 1; line < endLine; line++) {
        var b = state.bMarks[line] + state.tShift[line], e = state.eMarks[line], text = state.src.slice(b, e);
        if (b >= e && state.sCount[line] < state.blkIndent) break;
        at = text.indexOf(close);
        if (at >= 0) {
          body.push(env ? text.slice(0, at + close.length) : text.slice(0, at));
          found = true;
          break;
        }
        body.push(text);
      }
    }
    if (!found) return false;
    if (silent) return true;
    state.line = line + 1;
    var token = state.push("math_block", "math", 0);
    token.block = true;
    token.content = body.join("\n").trim();
    token.map = [startLine, state.line];
    return true;
  }

  md.inline.ruler.before("escape", "math_inline", mathInline);
  md.block.ruler.before("fence", "math_block", mathBlock, { alt: ["paragraph", "reference", "blockquote", "list"] });
  md.renderer.rules.math_inline = function (t, i) { return texToHTML(t[i].content, false); };
  md.renderer.rules.math_display_inline = function (t, i) { return '<span class="math-display">' + texToHTML(t[i].content, true) + "</span>"; };
  md.renderer.rules.math_block = function (t, i) { return '<div class="math-display">' + texToHTML(t[i].content, true) + "</div>\n"; };

  // ---- The new look (Mochi sets data-look on <html> before this page's own files are read): notes, marked words and
  // tables that scroll by themselves. Today's look shows the first two as they were typed.
  var paper = document.documentElement.getAttribute("data-look") === "akari";
  // Art's "bell" (docs/redesign/prototype/icons.js).
  var BELL = '<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><path d="M5.5 12.6l5 0-.09 .5-.14 .45-.2 .38-.32 .42-.3 .25-.47 .24-.39 .11-.59 .05-.59-.05-.39-.11-.47-.24-.3-.25-.32-.42-.2-.38-.14-.45z"/><path d="M4.3 3.03l.38-.37 .58-.42 .63-.31 .67-.21 .71-.13 .72-.03 .25 .05 .21 .13 .14 .21 .05 .24-.05 .25-.13 .21-.21 .14-1.11 .13-.74 .23-.53 .3-.78 .67-.26 .07-.27-.05-.23-.14-.15-.21-.07-.26 .05-.27zM5.41 3.75l-.37 .59-.25 .73-.08 .66-.04 1.19-.07 .86-.13 .77-.18 .67-.23 .6-.35 .66-.86 1.17 .16-.18 .08-.24-.03-.25-.12-.22-.2-.14-.44-.08 11.4 0-.41 .11-.19 .14-.14 .19-.05 .25 .05 .25 .15 .2-.86-1.18-.34-.66-.22-.61-.18-.68-.12-.77-.09-1.86-.07-.52-.15-.57-.27-.58-.45-.56-.61-.44-.79-.29-1.19-.23-.18-.13-.13-.19-.04-.22 .05-.22 .13-.18 .19-.13 .75-.06 .69 .05 .5 .11 .62 .23 .44 .22 .53 .36 .36 .32 .32 .37 .28 .41 .29 .61 .23 .83 .08 .72 .07 1.59 .19 1.09 .18 .6 .28 .61 .35 .55 .49 .65 .05 .25-.05 .25-.14 .19-.19 .14-.41 .11-11.4 0-.44-.08-.2-.14-.12-.22-.03-.25 .08-.24 .44-.54 .35-.55 .29-.6 .18-.6 .21-1.22 .12-2.19 .16-.71 .21-.5 .28-.45 .35-.39 .61-.45 .24-.04 .23 .06 .19 .14 .12 .2 .04 .24-.06 .23zM7.21 2.2l0-1 .06-.3 .17-.26 .26-.17 .3-.06 .3 .06 .26 .17 .17 .26 .06 .3 0 1-.06 .3-.17 .26-.26 .17-.3 .06-.3-.06-.26-.17-.17-.26z"/></svg>';

  // ==marked words==. "a == b" and "x==y" are not.
  function marked(state, silent) {
    var s = state.src, pos = state.pos, max = state.posMax, start = pos + 2;
    if (s.slice(pos, start) !== "==" || start >= max || isWord(s.charAt(pos - 1)) || /[\s=]/.test(s.charAt(start))) return false;
    var end = s.indexOf("==", start + 1);
    if (end < 0 || end + 2 > max || isSpace(s.charAt(end - 1)) || isWord(s.charAt(end + 2)) || s.charAt(end + 2) === "=" || s.slice(start, end).indexOf("\n\n") >= 0) return false;
    if (!silent) {
      state.push("mark_open", "mark", 1);
      state.pos = start; state.posMax = end;
      state.md.inline.tokenize(state);
      state.posMax = max;
      state.push("mark_close", "mark", -1);
    }
    state.pos = end + 2;
    return true;
  }

  // A quote that begins with "[!note] Title" is a note: the title (or the word itself), then what it says.
  function notes(state) {
    var t = state.tokens, T = state.Token;
    for (var i = 0; i + 2 < t.length; i++) {
      if (t[i].type !== "blockquote_open" || t[i + 1].type !== "paragraph_open" || t[i + 2].type !== "inline") continue;
      var m = /^\[!([\w-]+)\][+-]?[ \t]*([^\n]*)(?:\n([\s\S]*))?$/.exec(t[i + 2].content);
      if (!m) continue;
      var close = i + 3;
      while (close < t.length && !(t[close].type === "blockquote_close" && t[close].level === t[i].level)) close++;
      t[i].tag = "div"; t[i].attrSet("class", "call"); t[i].attrSet("role", "note");
      if (t[close]) t[close].tag = "div";
      var word = m[1].replace(/-/g, " ").toLowerCase();
      var bell = new T("html_block", "", 0), open = new T("paragraph_open", "p", 1), title = new T("inline", "", 0), end = new T("paragraph_close", "p", -1);
      bell.content = BELL;
      open.block = end.block = true; open.attrSet("class", "title");
      title.content = m[2].trim() || word.charAt(0).toUpperCase() + word.slice(1);
      title.children = []; title.map = t[i + 2].map; title.level = t[i + 2].level;
      if (m[3] && m[3].trim()) { t[i + 2].content = m[3]; t.splice(i + 1, 0, bell, open, title, end); } else t.splice(i + 1, 3, bell, open, title, end);
    }
  }

  // The scroller around a table is what has its outline and round corners.
  function frameTables(root) {
    root.querySelectorAll("table").forEach(function (table) {
      if (table.closest(".katex") || table.parentNode.closest && table.parentNode.closest("table")) return;
      var frame = document.createElement("div");
      frame.className = "table";
      table.parentNode.replaceChild(frame, table);
      frame.appendChild(table);
    });
  }

  if (paper) {
    md.inline.ruler.before("emphasis", "marked", marked);
    md.core.ruler.after("block", "notes", notes);
  }

  // Added now, after this page's own files have loaded relative to it.
  var base = document.createElement("base");
  document.head.appendChild(base);

  function slug(text, seen) {
    var s = text.trim().toLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, "").replace(/\s+/g, "-");
    var n = seen[s] || 0;
    seen[s] = n + 1;
    return n ? s + "-" + n : s;
  }

  function anchor(root) {
    var seen = {};
    root.querySelectorAll("h1,h2,h3,h4,h5,h6").forEach(function (h) { if (!h.id) h.id = slug(h.textContent, seen); });
  }

  function same(a, b) {
    if (a.nodeType !== b.nodeType) return false;
    return a.nodeType === 1 ? a.outerHTML === b.outerHTML : a.nodeValue === b.nodeValue;
  }

  // ---- Web images. The page can't load them (its policy blocks the network); each one is a quiet placeholder
  // with its alt text and site. Once the reader has asked for this document's images, Mochi passes what it allows
  // (`allowed`: true, or a list of URLs) and those load through mochi-img:, which Mochi serves; the rest stay
  // placeholders. Only https is ever offered.
  var allowed = null, blocked = [];

  // An http(s) URL (also "//host/…"), or null for anything local.
  function webURL(raw) {
    raw = (raw || "").replace(/[\t\r\n]/g, "").trim();
    if (!/^(https?:|\/\/)/i.test(raw)) return null;
    try { return new URL(raw, "https://localhost/"); } catch (e) { return null; }
  }
  function loadable(u) { return u.protocol === "https:" && !u.username && !u.password; }
  function mayLoad(u) { return loadable(u) && (allowed === true || (!!allowed && allowed.indexOf(u.href) >= 0)); }
  function served(u) { return "mochi-img://web/?u=" + encodeURIComponent(u.href); }

  function candidates(srcset) {
    return (srcset || "").split(/,\s+/).map(function (c) {
      var p = c.trim().split(/\s+/);
      return { raw: p[0], url: webURL(p[0]), size: p.slice(1).join(" ") };
    }).filter(function (c) { return c.raw; });
  }

  // The text is drawn by CSS from attributes, so headings, the outline, anchors and find don't pick it up.
  function placeholder(img, u, failed) {
    var alt = (img.getAttribute("alt") || "").trim() || "Image", site = u.host;
    var s = document.createElement("span");
    s.className = "mochi-img";
    s.setAttribute("role", "img");
    s.setAttribute("aria-label", (alt === "Image" ? alt : alt + ", image") + " from " + site + (failed ? ", couldn't be loaded" : ", not loaded"));
    s.title = (failed ? "Couldn't load " : loadable(u) ? "Not loaded: " : "Not loaded (only https images can be): ") + u.href;
    var a = document.createElement("span"), b = document.createElement("span");
    a.className = "alt"; a.setAttribute("data-t", alt);
    b.className = "site"; b.setAttribute("data-t", site);
    s.appendChild(a);
    s.appendChild(b);
    return s;
  }

  // On freshly rendered nodes, before they are shown.
  function webImages(root) {
    blocked = [];
    function want(u) { if (u && loadable(u) && blocked.indexOf(u.href) < 0) blocked.push(u.href); }
    root.querySelectorAll("img").forEach(function (img) {
      var picture = img.parentNode && img.parentNode.nodeName === "PICTURE" ? img.parentNode : null;
      var sets = (picture ? Array.prototype.slice.call(picture.querySelectorAll("source")) : []).concat([img]);
      var list = [];
      sets.forEach(function (el) { list = list.concat(candidates(el.getAttribute("srcset"))); });
      var main = webURL(img.getAttribute("src"));
      if (!main && !img.getAttribute("src")) main = list.map(function (c) { return c.url; }).filter(Boolean)[0] || null;
      if (main && !mayLoad(main)) {
        want(main);
        list.forEach(function (c) { want(c.url); });
        var shown = picture || img;
        shown.parentNode.replaceChild(placeholder(img, main, false), shown);
        return;
      }
      // Other sizes and themes of the same picture: the ones that may load, and local ones.
      sets.forEach(function (el) {
        if (!el.hasAttribute("srcset")) return;
        var keep = candidates(el.getAttribute("srcset")).filter(function (c) { return !c.url || mayLoad(c.url); }).map(function (c) {
          return (c.url ? served(c.url) : c.raw) + (c.size ? " " + c.size : "");
        });
        if (keep.length) el.setAttribute("srcset", keep.join(", "));
        else if (el === img) el.removeAttribute("srcset");
        else el.remove();
      });
      if (main) { img.setAttribute("data-web", main.href); img.setAttribute("src", served(main)); }
    });
  }

  // One that didn't arrive goes back to its placeholder instead of a broken picture.
  document.addEventListener("error", function (e) {
    var img = e.target, u = img && img.nodeName === "IMG" ? webURL(img.getAttribute("data-web")) : null;
    if (!u) return;
    var shown = img.parentNode && img.parentNode.nodeName === "PICTURE" ? img.parentNode : img;
    if (shown.parentNode) shown.parentNode.replaceChild(placeholder(img, u, true), shown);
  }, true);

  // A live reload changes a few blocks: keep every unchanged top-level node (the common head and tail)
  // and swap only the middle. Unchanged images stay decoded, so nothing flashes or jumps.
  function morph(doc, next) {
    var a = Array.prototype.slice.call(doc.childNodes), b = Array.prototype.slice.call(next.childNodes);
    var start = 0;
    while (start < a.length && start < b.length && same(a[start], b[start])) start++;
    var ea = a.length - 1, eb = b.length - 1;
    while (ea >= start && eb >= start && same(a[ea], b[eb])) { ea--; eb--; }
    var ref = a[ea + 1] || null;
    for (var i = start; i <= ea; i++) doc.removeChild(a[i]);
    for (var j = start; j <= eb; j++) doc.insertBefore(b[j], ref);
  }

  // Find in page: <mark class="mochi-find"> around each match, one of them "current".
  var found = { q: "", marks: [], i: -1 };

  function clearMarks() {
    var parents = [];
    found.marks.forEach(function (m) {
      var p = m.parentNode;
      if (!p) return;
      p.replaceChild(document.createTextNode(m.textContent), m);
      if (parents.indexOf(p) < 0) parents.push(p);
    });
    parents.forEach(function (p) { p.normalize(); });
    found.marks = [];
  }

  function mark(q, cap) {
    clearMarks();
    if (!q) return;
    var lower = q.toLowerCase(), doc = document.getElementById("doc");
    var walker = document.createTreeWalker(doc, NodeFilter.SHOW_TEXT, {
      acceptNode: function (n) {
        var t = n.parentNode && n.parentNode.nodeName;
        return t === "STYLE" || t === "SCRIPT" ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
      }
    });
    var nodes = [];
    while (walker.nextNode()) nodes.push(walker.currentNode);
    for (var k = 0; k < nodes.length && found.marks.length < cap; k++) {
      var node = nodes[k], text = node.nodeValue, lt = text.toLowerCase(), idx = lt.indexOf(lower);
      if (idx < 0) continue;
      var frag = document.createDocumentFragment(), last = 0;
      while (idx >= 0 && found.marks.length < cap) {
        frag.appendChild(document.createTextNode(text.slice(last, idx)));
        var m = document.createElement("mark");
        m.className = "mochi-find";
        m.textContent = text.slice(idx, idx + q.length);
        frag.appendChild(m);
        found.marks.push(m);
        last = idx + q.length;
        idx = lt.indexOf(lower, last);
      }
      frag.appendChild(document.createTextNode(text.slice(last)));
      node.parentNode.replaceChild(frag, node);
    }
  }

  // ---- A wide panel (akari.css, --column and [data-rail]). How wide the column is, and whether the headings stand
  // beside it: only with two or more of them, from 960 wide, and until 920 so that dragging the panel's edge just there
  // doesn't flip it to and fro. While the width changes, the line at the top of the view stays there.
  var root = document.documentElement, rail = null, heads = [], roomy = false, top = null, still = 0;

  function fillRail() {
    if (!paper) return;
    if (!rail) {
      rail = document.createElement("nav");
      rail.id = "rail";
      rail.setAttribute("aria-label", "Outline");
      document.body.appendChild(rail);
    }
    heads = Array.prototype.filter.call(document.querySelectorAll("#doc h1, #doc h2, #doc h3"), function (h) { return h.textContent.trim(); });
    // The document's own title is over it already.
    if (heads.length > 1 && heads[0].tagName === "H1" && !heads.slice(1).some(function (h) { return h.tagName === "H1"; })) heads.shift();
    var least = heads.reduce(function (n, h) { return Math.min(n, +h.tagName.charAt(1)); }, 6);
    rail.textContent = "";
    heads.forEach(function (h) {
      var a = document.createElement("a");
      a.setAttribute("href", "#" + encodeURIComponent(h.id));
      a.textContent = h.textContent.trim();
      if (+h.tagName.charAt(1) > least) a.className = "sub";
      rail.appendChild(a);
    });
  }
  function fit() {
    if (!paper) return;
    var w = window.innerWidth, on, need = 620;
    roomy = w >= (roomy ? 920 : 960);
    on = roomy && heads.length > 1;
    if (on) root.setAttribute("data-rail", ""); else root.removeAttribute("data-rail");
    root.style.setProperty("--column", "620px");
    if (w > 700) document.querySelectorAll("#doc > pre, #doc > .table").forEach(function (b) { need = Math.max(need, b.scrollWidth); });
    root.style.setProperty("--column", Math.max(620, Math.min(need, 960, w - 48 - (on ? 248 : 0))) + "px");
  }
  // Which heading the reader is under, and what is at the top of the view.
  function look() {
    if (!paper) return;
    top = null;
    if (window.scrollY > 0) {
      var kids = document.getElementById("doc").children;
      for (var i = 0; i < kids.length; i++) {
        var r = kids[i].getBoundingClientRect();
        if (r.bottom > 0) { top = { el: kids[i], part: r.top < 0 ? -r.top / r.height : 0, gap: Math.max(0, r.top) }; break; }
      }
    }
    if (!root.hasAttribute("data-rail")) return;
    var here = -1, end = window.scrollY > 0 && window.scrollY + window.innerHeight >= root.scrollHeight - 2;
    for (var k = 0; k < heads.length; k++) { if (heads[k].getBoundingClientRect().top <= 64) here = k; else break; }
    if (end) here = heads.length - 1;
    for (var j = 0; j < rail.children.length; j++) {
      var a = rail.children[j];
      if (a.classList.contains("here") === (j === here)) continue;
      a.classList.toggle("here", j === here);
      if (j !== here) { a.removeAttribute("aria-current"); continue; }
      a.setAttribute("aria-current", "true");
      if (a.offsetTop < rail.scrollTop) rail.scrollTop = a.offsetTop;
      else if (a.offsetTop + a.offsetHeight > rail.scrollTop + rail.clientHeight) rail.scrollTop = a.offsetTop + a.offsetHeight - rail.clientHeight;
    }
  }
  if (paper) {
    var wide = window.innerWidth;
    window.addEventListener("scroll", function () { if (performance.now() > still) look(); }, { passive: true });
    window.addEventListener("resize", function () {
      if (window.innerWidth === wide) { look(); return; }
      wide = window.innerWidth;
      var keep = top;
      fit();
      if (keep && keep.el.isConnected) {
        var r = keep.el.getBoundingClientRect();
        window.scrollTo(0, window.scrollY + r.top + keep.part * r.height - keep.gap);
      }
      // the scroll this makes is not the reader's: what was at the top stays what is kept
      still = performance.now() + 120;
      look();
      top = keep || top;
    });
  }

  // Puts rendered HTML on the page (see mochi.render for the arguments).
  function place(html, baseHref, keepScroll, restoreY) {
    var restoring = restoreY >= 0;
    var morphing = keepScroll && !restoring;
    keepScroll = keepScroll || restoring;
    var y = restoring ? restoreY : keepScroll ? window.scrollY : 0;
    if (keepScroll) document.body.style.minHeight = Math.max(document.documentElement.scrollHeight, y + window.innerHeight) + "px";
    base.setAttribute("href", baseHref);
    var doc = document.getElementById("doc");
    var q = found.q;
    clearMarks();
    var next = document.createElement("article");
    next.innerHTML = html;
    // Nothing a document needs, and the ways left to make a page look up or connect to a site by itself.
    next.querySelectorAll("link, meta, base").forEach(function (n) { n.remove(); });
    anchor(next);
    webImages(next);
    if (paper) frameTables(next);
    if (morphing) morph(doc, next);
    else { doc.innerHTML = ""; while (next.firstChild) doc.appendChild(next.firstChild); }
    fillRail();
    fit();
    if (q) { mark(q, 2000); found.i = Math.min(found.i, found.marks.length - 1); setCurrent(false); }
    window.scrollTo(0, y);
    look();
    // Images load after this returns; hold the old height until they have, so the reader
    // doesn't get pulled up while they size themselves.
    var pending = Array.prototype.filter.call(doc.querySelectorAll("img"), function (i) { return !i.complete; });
    var release = function () { document.body.style.minHeight = ""; };
    if (!keepScroll || !pending.length) { release(); return true; }
    Promise.all(pending.map(function (i) { return i.decode().catch(function () {}); })).then(release);
    return true;
  }

  window.mochi = {
    // source: the Markdown text. baseHref: the file's folder as a mochi-doc:// URL.
    // keepScroll: a live reload of the same file, so stay where the reader was (and morph in place).
    // restoreY >= 0: a fresh page re-opening a document at a remembered position.
    // images: the web images that may load (null: none, true: any https one, or a list of URLs).
    // Returns the URLs of the https images left as placeholders, or a promise of them when the document has
    // math and KaTeX loads first.
    render: function (source, baseHref, keepScroll, restoreY, images) {
      needsKatex = false;
      allowed = images;
      var html = md.render(source);
      if (!needsKatex) { place(html, baseHref, keepScroll, restoreY); return blocked; }
      return loadKatex().then(function () {
        if (window.katex) html = md.render(source);
        place(html, baseHref, keepScroll, restoreY);
        // KaTeX's fonts load when first laid out: wait for them (briefly), so the page Mochi shows
        // doesn't reflow under the reader a moment later.
        void document.body.offsetHeight;
        var settle = new Promise(function (r) { setTimeout(r, 400); });
        return Promise.race([document.fonts ? document.fonts.ready : settle, settle]).then(function () { return blocked; });
      });
    },

    // name: "dark" | "light"; vars: CSS custom properties from DesignTokens.swift.
    setTheme: function (name, vars) {
      var root = document.documentElement;
      root.className = name;
      if (vars) for (var k in vars) root.style.setProperty(k, vars[k]);
    },

    // Returns [count, current index]. direction 0 searches again in place; ±1 moves; "" clears.
    // `stay`: the text was replaced under the reader, so nothing scrolls.
    find: function (q, direction, cap, stay) {
      if (!q) { clearMarks(); found.q = ""; found.i = -1; return [0, -1]; }
      if (q !== found.q || direction === 0) {
        var keep = q === found.q ? found.i : -1;
        mark(q, cap);
        found.q = q;
        if (keep >= 0 && keep < found.marks.length) found.i = keep;
        else {
          // The first match at or below the top of the view.
          found.i = found.marks.length ? 0 : -1;
          for (var i = 0; i < found.marks.length; i++) {
            if (found.marks[i].getBoundingClientRect().top >= 0) { found.i = i; break; }
          }
        }
      } else if (found.marks.length) {
        found.i = (found.i + direction + found.marks.length) % found.marks.length;
      }
      setCurrent(!stay);
      return [found.marks.length, found.i];
    },

    outline: function () {
      return Array.prototype.map.call(document.querySelectorAll("#doc h1, #doc h2, #doc h3, #doc h4"), function (h) {
        return [Number(h.tagName.charAt(1)), h.textContent.trim(), h.id];
      });
    },

    jump: function (id) {
      var el = document.getElementById(id);
      if (el) el.scrollIntoView({ block: "start" });
    },

    scrollY: function () { return window.scrollY; }
  };

  function setCurrent(scroll) {
    found.marks.forEach(function (m, i) { m.classList.toggle("current", i === found.i); });
    var cur = found.marks[found.i];
    if (scroll && cur) cur.scrollIntoView({ block: "center" });
  }

  // In-page anchors scroll here; everything else is Mochi's to decide (WKNavigationDelegate).
  document.addEventListener("click", function (e) {
    var a = e.target.closest && e.target.closest("a[href^='#']");
    if (!a) return;
    e.preventDefault();
    var id = decodeURIComponent(a.getAttribute("href").slice(1));
    var el = document.getElementById(id) || document.getElementsByName(id)[0];
    if (el) el.scrollIntoView();
  });
})();
