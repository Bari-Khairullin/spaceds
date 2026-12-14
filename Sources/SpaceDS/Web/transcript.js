"use strict";

const transcript = document.getElementById("transcript");
let chatID;
let lastTurnID;
let playedFlight;
let activeFlight;
let nativeTransfer;
const CARD_REVEAL_MS = 380;
const TEXT_REVEAL_MS = 240;
const STATUS_EXIT_MS = 155;
let replyStarted;
let textStarted;
let visibleWaitingLabel;
let revealLatest = false;
// The thinking dots are rebuilt with every streaming update; a negative delay
// derived from the clock keeps their pulse continuous instead of restarting it.
const PULSE_MS = 1150;
// Answer auto-follow: while a reply streams in, ease the viewport toward the
// point where the last question sits just below the top edge. A short answer
// keeps the view at the bottom instead.
const FOLLOW_TOP = 12;
const FOLLOW_TAU = 78;
const FOLLOW_MAX_SPEED = 1.8;
const FOLLOW_RAMP_MS = 100;
const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)");
let followAnswer = false;
let followTarget = null;
let followFrame = null;
let followLast = 0;
let followRampStart = null;
let followWritten = 0;
let lastStreaming = false;

function element(tag, parent, text) {
    const node = document.createElement(tag);
    if (text !== undefined) node.textContent = text;
    parent.append(node);
    return node;
}

function link(parent, label, address) {
    try {
        const url = new URL(address);
        if (!["https:", "http:"].includes(url.protocol)) return false;
        element("a", parent, label).href = url.href;
        return true;
    } catch {
        return false;
    }
}

function inline(parent, text) {
    const tokens = /`([^`\n]+)`|\$([^$\n]+)\$|\\\((.+?)\\\)|\*\*(.+?)\*\*|\*([^*\n]+)\*|\[([^\]\n]+)\]\((https?:\/\/[^\s)]+)\)|(https?:\/\/[^\s<>]+)/g;
    let offset = 0;
    for (const match of text.matchAll(tokens)) {
        if (match.index > offset) parent.append(text.slice(offset, match.index));
        if (match[1]) element("code", parent, match[1]);
        else if (match[2] || match[3]) formula(parent, match[2] ?? match[3], false);
        else if (match[4]) inline(element("strong", parent), match[4]);
        else if (match[5]) inline(element("em", parent), match[5]);
        else if (match[6]) {
            if (!link(parent, match[6], match[7])) parent.append(match[0]);
        } else {
            const url = match[8].replace(/[.,;:!?]+$/, "");
            if (!link(parent, url, url)) parent.append(match[0]);
            else if (url.length < match[8].length) parent.append(match[8].slice(url.length));
        }
        offset = match.index + match[0].length;
    }
    if (offset < text.length) parent.append(text.slice(offset));
}

function formula(parent, source, displayMode) {
    const node = element(displayMode ? "div" : "span", parent);
    try {
        katex.render(source, node, { displayMode, trust: false, maxExpand: 500, maxSize: 15 });
    } catch {
        node.textContent = source;
    }
}

// Keep the unchanged prefix in place, including KaTeX DOM and horizontal
// scroll positions. Tokenize the whole input because a closing math delimiter
// can change the interpretation of earlier paragraphs.
const streamingBlocks = new WeakMap();

function markdown(parent, text, complete) {
    const previous = streamingBlocks.get(parent) ?? [];
    const next = [];
    let keeping = true;
    function block(type, source, draw) {
        const old = previous[next.length];
        if (keeping && old?.type === type && old.source === source) {
            next.push(old);
            return;
        }
        if (keeping) {
            keeping = false;
            trim();
        }
        draw();
        next.push({type, source, end: parent.childElementCount});
    }
    function trim() {
        const count = next.at(-1)?.end ?? 0;
        while (parent.childElementCount > count) parent.lastElementChild.remove();
    }
    function paragraphs(value) {
        for (const paragraph of value.split(/\n(?:[ \t]*\n)+/)) {
            if (paragraph.trim()) block("prose", paragraph, () => prose(parent, paragraph));
        }
    }

    const blocks = /(^ {0,3}```[^\n]*\n([\s\S]*?)(?:^ {0,3}```[ \t]*$|$(?![\s\S])))|\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]/gm;
    let offset = 0;
    for (const match of text.matchAll(blocks)) {
        paragraphs(text.slice(offset, match.index));
        if (match[1]) {
            block(complete ? "code" : "draft-code", match[1], () => {
                const language = /^ *```([\w+#.-]{1,24})\s*$/i.exec(match[1].split("\n", 1)[0])?.[1];
                const panel = element("div", parent);
                panel.className = "code-panel";
                if (language) {
                    const bar = element("div", panel);
                    bar.className = "code-bar";
                    element("span", bar, language);
                    if (complete && /^(python|py|latex|tex)$/i.test(language) && /\n *```[ \t]*$/.test(match[1])) {
                        saveScriptButton(bar, language.toLowerCase(), match[2]);
                    }
                }
                element("code", element("pre", panel), match[2]);
            });
        } else {
            block("math", match[0], () => formula(parent, match[3] ?? match[4], true));
        }
        offset = match.index + match[0].length;
    }
    paragraphs(text.slice(offset));
    trim();
    if (complete) streamingBlocks.delete(parent);
    else streamingBlocks.set(parent, next);
}

function saveScriptButton(parent, language, source) {
    const button = element("button", parent, "Save Script");
    button.onclick = () => window.webkit.messageHandlers.saveScript.postMessage({language, source});
}

function tableCells(line) {
    const cells = [""];
    for (const [token] of line.trim().matchAll(/\\[|\\]|`[^`]*`|[^]/g)) {
        if (token === "|") cells.push("");
        else cells[cells.length - 1] += token === "\\|" ? "|" : token;
    }
    if (cells.length === 1) return [];
    if (!cells[0]) cells.shift();
    if (!cells.at(-1)) cells.pop();
    return cells.map(value => value.trim());
}

function tableAt(parent, lines, start) {
    if (!lines[start].includes("|") || !lines[start + 1]?.includes("-")) return;
    const headers = tableCells(lines[start]);
    const rules = tableCells(lines[start + 1]);
    if (!headers.length || headers.length !== rules.length ||
        !rules.every(rule => /^:?-{3,}:?$/.test(rule))) return;
    const frame = element("div", parent);
    frame.className = "table-frame";
    const table = element("table", frame);
    const alignments = rules.map(rule => rule.endsWith(":")
        ? (rule.startsWith(":") ? "center" : "right") : "left");
    function row(section, tag, cells) {
        const tr = element("tr", section);
        headers.forEach((_, index) => {
            const cell = element(tag, tr);
            cell.style.textAlign = alignments[index];
            inline(cell, cells[index] ?? "");
        });
    }
    row(element("thead", table), "th", headers);
    const body = element("tbody", table);
    let end = start + 2;
    while (end < lines.length) {
        const cells = tableCells(lines[end]);
        if (!cells.length || cells.length > headers.length) break;
        row(body, "td", cells);
        end++;
    }
    return end;
}

function prose(parent, text) {
    let block;
    const lines = text.split("\n");
    for (let i = 0; i < lines.length; i++) {
        const end = tableAt(parent, lines, i);
        if (end !== undefined) {
            i = end - 1;
            block = undefined;
            continue;
        }
        const line = lines[i];
        const heading = /^(#{1,6})\s+(.+)$/.exec(line);
        const item = /^\s*(?:([-+*])|(\d+)\.)\s+(.+)$/.exec(line);
        if (!line.trim()) {
            block = undefined;
        } else if (heading) {
            inline(element("h" + Math.min(heading[1].length, 3), parent), heading[2]);
            block = undefined;
        } else if (item) {
            const tag = item[1] ? "UL" : "OL";
            if (block?.tagName !== tag) block = element(tag.toLowerCase(), parent);
            inline(element("li", block), item[3]);
        } else if (line.startsWith("> ")) {
            inline(element("blockquote", parent), line.slice(2));
            block = undefined;
        } else {
            if (block?.tagName !== "P") block = element("p", parent);
            else element("br", block);
            inline(block, line);
        }
    }
}

function answerTarget() {
    const scroller = document.scrollingElement;
    const max = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
    const message = transcript.querySelector("article:last-child .user-message");
    if (!message) return max;
    const top = message.getBoundingClientRect().top + scroller.scrollTop;
    return Math.floor(Math.max(0, Math.min(top - FOLLOW_TOP, max)));
}

function followScroll(target, afterLanding = false) {
    followTarget = target;
    if (reduceMotion.matches) {
        writeOffset(target);
        followTarget = null;
        return;
    }
    if (followFrame == null) {
        followLast = 0;
        followRampStart = afterLanding ? performance.now() : null;
        followFrame = requestAnimationFrame(followTick);
    }
}

function followTick(now) {
    followFrame = null;
    if (followTarget == null) return;
    const scroller = document.scrollingElement;
    const step = followLast ? Math.min(48, now - followLast) : 16;
    followLast = now;
    const delta = followTarget - scroller.scrollTop;
    if (Math.abs(delta) <= 1) {
        writeOffset(followTarget);
        offerMessageTransfer();
        followTarget = null;
        followLast = 0;
        return;
    }
    // Time-based easing: quick to settle, but no visible jumps.
    const eased = Math.abs(delta) * (1 - Math.exp(-step / FOLLOW_TAU));
    const ramp = followRampStart == null ? 1 : Math.min(1, (now - followRampStart + step) / FOLLOW_RAMP_MS);
    const distance = Math.max(1, Math.min(eased, step * FOLLOW_MAX_SPEED) * ramp);
    writeOffset(scroller.scrollTop + Math.sign(delta) * distance);
    if (!offerMessageTransfer()) followFrame = requestAnimationFrame(followTick);
}

function stopFollowing() {
    followAnswer = false;
    followTarget = null;
    if (followFrame != null) {
        cancelAnimationFrame(followFrame);
        followFrame = null;
    }
    followLast = 0;
}

function writeOffset(offset) {
    const scroller = document.scrollingElement;
    scroller.scrollTop = offset;
    followWritten = scroller.scrollTop;
    if (activeFlight) activeFlight.copy.style.top = `${activeFlight.top - followWritten}px`;
}

function reveal(node, started, animation, duration) {
    const elapsed = performance.now() - started;
    if (elapsed < duration && !node.classList.contains(animation)) {
        node.classList.add(animation);
        node.style.animationDelay = `${-elapsed}ms`;
        node.style.animationDuration = `${duration}ms`;
    }
}

function responseStatus(answer, title) {
    const status = element("div", answer);
    status.className = "response-status";
    const dots = element("span", status);
    dots.className = "response-status-dots";
    dots.setAttribute("aria-hidden", "true");
    const phase = performance.now() % PULSE_MS;
    for (let i = 0; i < 3; i++) {
        const dot = element("i", dots);
        dot.style.animationDelay = `${-((phase + i * 130) % PULSE_MS)}ms`;
    }
    element("span", status, title);
    return status;
}

function presentLatestReply() {
    const waitingForLanding = Boolean(activeFlight || nativeTransfer);
    transcript.classList.toggle("awaiting-reply", waitingForLanding);
    if (waitingForLanding || !revealLatest || reduceMotion.matches) return;
    const answer = transcript.querySelector("article:last-child .answer");
    if (!answer?.firstChild) return;

    replyStarted ??= performance.now();
    reveal(answer, replyStarted, "enter", CARD_REVEAL_MS);
    const body = answer.querySelector(".reply-text");
    if (!body) {
        visibleWaitingLabel = answer.querySelector(".response-status > span:last-child")?.textContent;
        return;
    }

    textStarted ??= performance.now();
    reveal(body, textStarted, "enter", TEXT_REVEAL_MS);
    if (visibleWaitingLabel && performance.now() - textStarted < STATUS_EXIT_MS
        && !answer.querySelector(".response-status.leaving")) {
        const status = responseStatus(answer, visibleWaitingLabel);
        status.setAttribute("aria-hidden", "true");
        reveal(status, textStarted, "leaving", STATUS_EXIT_MS);
        status.addEventListener("animationend", (event) => {
            if (event.target === status) status.remove();
        });
    }
}

// Keep just the active turn for Swift's text-only patches.
let stream;
function appendReply(delta) {
    if (!stream) throw new Error("Missing streaming turn");
    stream.live += delta;
    render(stream);
}

function render(snapshot) {
    const scroller = document.scrollingElement;
    const previousOffset = scroller.scrollTop;
    const changedChat = chatID !== snapshot.id;
    const lastTurn = snapshot.turns[snapshot.turns.length - 1];
    const newTurn = lastTurn?.id !== lastTurnID;
    const sentHere = Boolean(snapshot.flightID && snapshot.flightID !== playedFlight
        && snapshot.flightID === lastTurn?.id);
    const generating = Boolean(lastTurn && snapshot.live != null);
    const startedGenerating = generating && !lastStreaming;
    // The question and attachments are fixed once sent. Keep the question's
    // animation attached to the same node while the latest answer is replaced.
    const retainedArticle = !changedChat && !newTurn && snapshot.turns.length === 1
        && snapshot.start === transcript.childElementCount - 1 ? transcript.lastElementChild : null;
    if (changedChat || newTurn) {
        finishFlight();
        cancelMessageTransfer();
    } else if (nativeTransfer && nativeTransfer.id !== snapshot.transferID) {
        finishMessageTransfer(nativeTransfer.id);
    } else if (nativeTransfer?.animation && !retainedArticle) {
        cancelMessageTransfer();
    }
    if (changedChat || newTurn || startedGenerating) {
        stopFollowing();
        followAnswer = sentHere || (!changedChat && startedGenerating);
        revealLatest = sentHere || !changedChat;
        replyStarted = undefined;
        textStarted = undefined;
        visibleWaitingLabel = undefined;
    }
    lastStreaming = generating;
    if (!generating) stream = undefined;
    else if (snapshot !== stream) {
        stream = {...snapshot, start: snapshot.start + snapshot.turns.length - 1, turns: [lastTurn]};
    }
    chatID = snapshot.id;
    lastTurnID = lastTurn?.id;
    if (!retainedArticle) {
        while (transcript.childElementCount > snapshot.start) transcript.lastElementChild.remove();
    }

    for (const [index, turn] of snapshot.turns.entries()) {
        const article = retainedArticle ?? element("article", transcript);
        if (!retainedArticle && (turn.question || turn.attachments?.length)) {
            const message = element("div", article);
            message.className = "user-message";
            if (turn.question) element("div", message, turn.question).className = "question";
            if (turn.attachments?.length) {
                const attachments = element("div", message);
                attachments.className = "sent-attachments";
                for (const attachment of turn.attachments) {
                    const chip = element("span", attachments);
                    chip.className = attachment.pasted ? "sent-attachment pasted-image" : "sent-attachment";
                    if (attachment.pasted) {
                        const icon = element("span", chip);
                        icon.className = "pasted-image-icon";
                        icon.setAttribute("aria-hidden", "true");
                    }
                    element("span", chip, attachment.name);
                }
            }
        }
        const latest = index === snapshot.turns.length - 1;
        const streaming = latest && generating;
        const text = turn.answer ?? (streaming ? snapshot.live : null);
        const existing = retainedArticle?.querySelector(".reply-text");
        if (existing && streaming && !turn.answer && text) {
            markdown(existing, text, false);
            continue;
        }
        const answer = document.createElement("div");
        answer.className = "answer";
        const links = [];
        const seen = new Set();
        for (const citation of turn.citations) {
            if (seen.has(citation.url)) continue;
            const holder = document.createElement("div");
            if (link(holder, citation.title, citation.url)) {
                seen.add(citation.url);
                const anchor = holder.firstElementChild;
                anchor.className = "source-link";
                links.push(anchor);
            }
        }
        // Search answers put their evidence first; other answers keep sources
        // at the end.
        const drawSources = (leading) => {
            if (!links.length) return;
            const sources = element("div", answer);
            sources.className = leading ? "sources leading" : "sources";
            if (leading) element("div", sources, "Sources").className = "sources-label";
            for (const anchor of links) sources.append(anchor);
        };
        if (turn.search) drawSources(true);
        if (text) {
            const body = existing ?? document.createElement("div");
            answer.append(body);
            body.className = "reply-text";
            markdown(body, text, Boolean(turn.answer));
        }
        if (turn.files?.length) {
            const files = element("div", answer);
            files.className = "generated-files";
            element("div", files, "Saved files").className = "generated-label";
            for (const file of turn.files) {
                const anchor = element("a", files, file.name);
                anchor.className = "generated-file";
                anchor.href = "#";
                anchor.title = file.path;
                anchor.onclick = (event) => {
                    event.preventDefault();
                    window.webkit.messageHandlers.openFile.postMessage({path: file.path});
                };
            }
        }
        if (streaming && (turn.answer || !snapshot.live)) {
            const status = responseStatus(answer, turn.answer ? "Preparing a new answer" : "Preparing your answer");
            status.setAttribute("role", "status");
        }
        if (!turn.search) drawSources(false);
        if (turn.answer) {
            const copy = element("button", answer);
            copy.className = "copy-answer";
            copy.innerHTML = `<svg width="16" height="16" viewBox="0 0 20 20" fill="none"
                stroke="currentColor" stroke-width="1.6" stroke-linecap="round"
                stroke-linejoin="round" aria-hidden="true">
                <path d="M5 13H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h7a2 2 0 0 1 2 2v1 M9 7h7a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2V9a2 2 0 0 1 2-2Z"/>
            </svg>`;
            const icon = copy.querySelector("path");
            const squares = icon.getAttribute("d");
            function showIcon(path, label) {
                icon.setAttribute("d", path);
                copy.title = label;
                copy.setAttribute("aria-label", label);
            }
            const reset = () => showIcon(squares, "Copy answer as Markdown");
            reset();
            let timer;
            copy.onclick = async () => {
                clearTimeout(timer);
                try {
                    await window.webkit.messageHandlers.copyAnswer.postMessage(turn.answer);
                    showIcon("M3 10l5 5 9-10", "Copied");
                } catch {
                    showIcon("M5 5l10 10M15 5L5 15", "Copy failed");
                }
                timer = setTimeout(reset, 1500);
            };
        }
        if (retainedArticle) article.lastElementChild.replaceWith(answer);
        else article.append(answer);
    }
    // Restore the offset after rebuilding the DOM. Only explicit sends and
    // new requests can resume following after the reader scrolls manually.
    writeOffset(changedChat && !sentHere
        ? (generating ? answerTarget() : scroller.scrollHeight) : previousOffset);
    if (sentHere) {
        playedFlight = snapshot.flightID;
        const message = transcript.querySelector("article:last-child .user-message");
        if (message && !reduceMotion.matches) {
            if (snapshot.transferID === snapshot.flightID) {
                nativeTransfer = { id: snapshot.transferID, offered: false };
                transcript.classList.add("sending");
            } else {
                flyMessage(message);
            }
        }
    }
    if (!offerMessageTransfer() && followAnswer && lastTurn && !nativeTransfer?.offered) {
        followScroll(answerTarget());
    }
    if (!generating) {
        followAnswer = false;
        visibleWaitingLabel = undefined;
    }
    presentLatestReply();
}

function offerMessageTransfer() {
    if (!nativeTransfer || nativeTransfer.offered) return false;
    const message = transcript.querySelector("article:last-child .user-message");
    const target = message?.getBoundingClientRect();
    const question = message?.querySelector(".question")?.getBoundingClientRect();
    if (!question || !target || target.top < 0 || target.top + Math.min(target.height, 56) > window.innerHeight) {
        return false;
    }

    // Keep the landing position still while AppKit carries the draft across the composer.
    nativeTransfer.offered = true;
    nativeTransfer.resume = followAnswer || followTarget != null;
    if (followFrame != null) cancelAnimationFrame(followFrame);
    followFrame = null;
    followTarget = null;
    followLast = 0;
    window.webkit.messageHandlers.messageTransfer.postMessage({
        id: nativeTransfer.id, x: String(question.left), y: String(question.top)
    });
    return true;
}

async function landMessageTransfer(id, x, y, duration, easing, fadeStart, fadeEnd) {
    if (nativeTransfer?.id !== id) return false;
    const message = transcript.querySelector("article:last-child .user-message");
    const question = message?.querySelector(".question")?.getBoundingClientRect();
    if (!question) return false;

    const animation = message.animate([
        { transform: `translate(${x - question.left}px, ${y - question.top}px)`, opacity: 0 },
        { opacity: 0, offset: fadeStart },
        { opacity: 1, offset: fadeEnd },
        { transform: "none", opacity: 1 }
    ], { duration, easing, fill: "both" });
    nativeTransfer.animation = animation;
    try {
        await animation.finished;
    } catch {
        return false;
    }
    if (nativeTransfer?.animation !== animation) return false;
    finishMessageTransfer(id);
    return true;
}

function finishMessageTransfer(id) {
    if (nativeTransfer?.id !== id) return;
    const resume = nativeTransfer.resume;
    nativeTransfer.animation?.cancel();
    nativeTransfer = undefined;
    transcript.classList.remove("sending");
    presentLatestReply();
    if (resume) followScroll(answerTarget(), true);
}

function cancelMessageTransfer() {
    if (!nativeTransfer) return;
    const id = nativeTransfer.id;
    nativeTransfer.animation?.cancel();
    nativeTransfer = undefined;
    transcript.classList.remove("sending");
    presentLatestReply();
    window.webkit.messageHandlers.messageTransfer.postMessage({id, cancel: "true"});
}

function flyMessage(message) {
    const scroller = document.scrollingElement;
    const target = message.getBoundingClientRect();
    if (target.bottom <= 0 || target.top >= window.innerHeight) return;

    // Keep the flying copy outside the transcript so streaming updates can redraw the answer.
    const copy = message.cloneNode(true);
    copy.classList.add("message-flight");
    copy.setAttribute("aria-hidden", "true");
    Object.assign(copy.style, {
        left: `${target.left}px`, top: `${target.top}px`, width: `${target.width}px`
    });
    document.body.append(copy);
    transcript.classList.add("sending");

    const rise = Math.min(16, Math.max(4, window.innerHeight - target.top - 6));
    const animation = copy.animate([
        { transform: `translateY(${rise}px)`, opacity: 0 },
        { transform: "translateY(0)", opacity: 1 }
    ], { duration: 300, easing: "cubic-bezier(.22, .72, .24, 1)", fill: "both" });
    activeFlight = { copy, animation, top: target.top + scroller.scrollTop };
    animation.onfinish = () => {
        if (activeFlight?.animation === animation) finishFlight();
    };
}

function finishFlight() {
    if (!activeFlight) return;
    activeFlight.animation.cancel();
    activeFlight.copy.remove();
    activeFlight = undefined;
    transcript.classList.remove("sending");
    presentLatestReply();
}

window.addEventListener("scroll", () => {
    const scroller = document.scrollingElement;
    if (Math.abs(scroller.scrollTop - followWritten) < 1.5) return;
    stopFollowing();
    finishFlight();
    cancelMessageTransfer();
});
["wheel", "touchstart"].forEach((type) => {
    window.addEventListener(type, () => {
        stopFollowing();
        finishFlight();
        cancelMessageTransfer();
    }, { passive: true });
});
window.addEventListener("keydown", (event) => {
    if (["ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End", " "].includes(event.key)) {
        stopFollowing();
        finishFlight();
        cancelMessageTransfer();
    }
});
window.addEventListener("resize", () => {
    if (nativeTransfer?.offered) cancelMessageTransfer();
    if (followAnswer || followTarget != null) followScroll(answerTarget());
    finishFlight();
});
reduceMotion.addEventListener("change", () => {
    finishFlight();
    cancelMessageTransfer();
    if (reduceMotion.matches && followTarget != null) followScroll(followTarget);
});
