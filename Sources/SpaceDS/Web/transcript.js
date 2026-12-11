"use strict";

const transcript = document.getElementById("transcript");
let chatID;
let turnCount = 0;
let lastQuestion;
let playedFlight;
let activeFlight;
// Turn index -> timestamp when its answer started revealing. Re-render reuses
// the elapsed time so streaming updates continue the same animation.
const REVEAL_MS = 300;
const revealStart = new Map();
// The thinking dots are rebuilt with every streaming update; a negative delay
// derived from the clock keeps their pulse continuous instead of restarting it.
const PULSE_MS = 1150;
// Answer auto-follow: while a reply streams in, ease the viewport toward the
// point where the last question sits just below the top edge. A short answer
// keeps the view at the bottom instead.
const FOLLOW_TOP = 12;
const FOLLOW_TAU = 55;
let followAnswer = false;
let followTarget = null;
let followFrame = null;
let followLast = 0;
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
        parent.append(text.slice(offset, match.index));
        if (match[1]) element("code", parent, match[1]);
        else if (match[2] || match[3]) formula(parent, match[2] ?? match[3], false);
        else if (match[4]) inline(element("strong", parent), match[4]);
        else if (match[5]) inline(element("em", parent), match[5]);
        else if (match[6]) {
            if (!link(parent, match[6], match[7])) parent.append(match[0]);
        } else {
            const url = match[8].replace(/[.,;:!?]+$/, "");
            if (link(parent, url, url)) parent.append(match[8].slice(url.length));
            else parent.append(match[0]);
        }
        offset = match.index + match[0].length;
    }
    parent.append(text.slice(offset));
}

function formula(parent, source, displayMode) {
    const node = element(displayMode ? "div" : "span", parent);
    try {
        katex.render(source, node, { displayMode, trust: false, maxExpand: 500, maxSize: 15 });
    } catch {
        node.textContent = source;
    }
}

function markdown(parent, text, complete) {
    const blocks = /(^ {0,3}```[^\n]*\n([\s\S]*?)(?:^ {0,3}```[ \t]*$|$(?![\s\S])))|\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]/gm;
    let offset = 0;
    for (const match of text.matchAll(blocks)) {
        prose(parent, text.slice(offset, match.index));
        if (match[1]) {
            element("code", element("pre", parent), match[2]);
            const language = /^ *```(python|py|latex|tex)\s*$/i.exec(match[1].split("\n")[0])?.[1].toLowerCase();
            if (complete && language && /\n *```[ \t]*$/.test(match[1])) {
                const button = element("button", parent, "Save Script");
                button.onclick = () => window.webkit.messageHandlers.saveScript.postMessage({language, source: match[2]});
            }
        }
        else formula(parent, match[3] ?? match[4], true);
        offset = match.index + match[0].length;
    }
    prose(parent, text.slice(offset));
}

function prose(parent, text) {
    let block;
    for (const line of text.split("\n")) {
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
    return Math.max(0, Math.min(top - FOLLOW_TOP, max));
}

function followScroll(target) {
    followTarget = target;
    if (followFrame == null) {
        followLast = 0;
        followFrame = requestAnimationFrame(followTick);
    }
}

function followTick(now) {
    followFrame = null;
    if (followTarget == null) return;
    const scroller = document.scrollingElement;
    const step = followLast ? Math.min(64, Math.max(8, now - followLast)) : 16;
    followLast = now;
    const delta = followTarget - scroller.scrollTop;
    if (Math.abs(delta) < 0.5) {
        scroller.scrollTop = followTarget;
        followTarget = null;
        followLast = 0;
        return;
    }
    // Time-based easing: quick to settle, but no visible jumps.
    scroller.scrollTop += delta * (1 - Math.exp(-step / FOLLOW_TAU));
    followFrame = requestAnimationFrame(followTick);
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

function render(snapshot) {
    const scroller = document.scrollingElement;
    const previousOffset = scroller.scrollTop;
    const changedChat = chatID !== snapshot.id;
    const previousQuestion = lastQuestion;
    const lastTurn = snapshot.turns[snapshot.turns.length - 1];
    const newTurn = snapshot.turns.length > turnCount || (lastTurn && lastTurn.question !== lastQuestion);
    const generating = Boolean(lastTurn && snapshot.live != null);
    const wasGenerating = lastStreaming;
    if (changedChat) {
        stopFollowing();
    } else if (newTurn || (generating && !wasGenerating)) {
        followAnswer = true;
    }
    lastStreaming = generating;
    if (changedChat || newTurn) finishFlight();
    chatID = snapshot.id;
    turnCount = snapshot.turns.length;
    lastQuestion = lastTurn?.question;
    if (changedChat) {
        // Opening a chat shows its history at rest; only fresh answers animate in.
        revealStart.clear();
        snapshot.turns.forEach((turn, index) => {
            if (turn.answer != null) revealStart.set(index, -Infinity);
        });
    } else if (lastTurn && lastTurn.question !== previousQuestion) {
        revealStart.delete(snapshot.turns.length - 1);
    }
    transcript.replaceChildren();

    for (const [index, turn] of snapshot.turns.entries()) {
        const article = element("article", transcript);
        if (turn.question || turn.attachments?.length) {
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
        const answer = element("div", article);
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
        const generating = index === snapshot.turns.length - 1 && snapshot.live != null;
        const text = turn.answer ?? (generating ? snapshot.live : null);
        if (index === snapshot.turns.length - 1 && turn.answer == null && snapshot.live == null) {
            // A retried turn loses its answer briefly; let the new one rise in.
            revealStart.delete(index);
        }
        if (text) markdown(answer, text, Boolean(turn.answer));
        // Fade the whole answer block in when the turn starts preparing, not when
        // the first token lands: the text then simply replaces the dots at full
        // opacity instead of restarting a rise-and-fade over growing content.
        if (index === snapshot.turns.length - 1 && (text || generating)) {
            if (!revealStart.has(index)) revealStart.set(index, performance.now());
            const elapsed = performance.now() - revealStart.get(index);
            if (elapsed < REVEAL_MS) {
                answer.classList.add("enter");
                answer.style.animationDelay = `${-elapsed}ms`;
            }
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
        if (generating && (turn.answer || !snapshot.live)) {
            const status = element("div", answer);
            status.className = "response-status";
            status.setAttribute("role", "status");
            const dots = element("span", status);
            dots.className = "response-status-dots";
            dots.setAttribute("aria-hidden", "true");
            const phase = performance.now() % PULSE_MS;
            for (let i = 0; i < 3; i++) {
                const dot = element("i", dots);
                dot.style.animationDelay = `${-((phase + i * 130) % PULSE_MS)}ms`;
            }
            element("span", status, turn.answer ? "Preparing a new answer" : "Preparing your answer");
        }
        if (!turn.search) drawSources(false);
    }
    // A newly sent question or a different chat lands at the bottom. While an
    // answer streams, ease the viewport down only until the last question
    // reaches the top of the panel; a short answer simply stays at the bottom.
    if (changedChat || newTurn) {
        scroller.scrollTop = scroller.scrollHeight;
    } else if (!followAnswer) {
        scroller.scrollTop = previousOffset;
    }
    if (followAnswer && lastTurn) followScroll(answerTarget());
    if (!generating && wasGenerating) followAnswer = false;
    if (snapshot.flightID && snapshot.flightID !== playedFlight) {
        playedFlight = snapshot.flightID;
        const message = transcript.querySelector("article:last-child .user-message");
        if (message && !matchMedia("(prefers-reduced-motion: reduce)").matches) flyMessage(message);
    }
}

function flyMessage(message) {
    const scroller = document.scrollingElement;
    let target = message.getBoundingClientRect();
    if (target.top < 0 || target.top >= window.innerHeight) {
        scroller.scrollTop += target.top - 12;
        target = message.getBoundingClientRect();
    }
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

    const rise = Math.min(30, Math.max(12, window.innerHeight - target.top + 18));
    const animation = copy.animate([
        { transform: `translate(0px, ${rise}px) scale(.94)`, opacity: 0 },
        { transform: "translate(0px, 1px) scale(1.004)", opacity: 1, offset: 0.86 },
        { transform: "translate(0px, 0px) scale(1)", opacity: 1 }
    ], { duration: 470, easing: "cubic-bezier(.2, .86, .26, 1.02)", fill: "both" });
    activeFlight = { copy, animation, scrollTop: scroller.scrollTop };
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
}

window.addEventListener("scroll", () => {
    if (followFrame != null) return;
    if (activeFlight && activeFlight.scrollTop !== document.scrollingElement.scrollTop) finishFlight();
});
["wheel", "touchstart"].forEach((type) => {
    window.addEventListener(type, () => {
        stopFollowing();
        finishFlight();
    }, { passive: true });
});
window.addEventListener("keydown", (event) => {
    if (["ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End", " "].includes(event.key)) {
        stopFollowing();
        finishFlight();
    }
});
window.addEventListener("resize", () => {
    stopFollowing();
    finishFlight();
});
matchMedia("(prefers-reduced-motion: reduce)").addEventListener("change", finishFlight);
