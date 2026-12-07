"use strict";

const transcript = document.getElementById("transcript");
let chatID;
let turnCount = 0;
let lastQuestion;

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

function render(snapshot) {
    const scroller = document.scrollingElement;
    const previousOffset = scroller.scrollTop;
    const changedChat = chatID !== snapshot.id;
    const lastTurn = snapshot.turns[snapshot.turns.length - 1];
    const newTurn = snapshot.turns.length > turnCount || (lastTurn && lastTurn.question !== lastQuestion);
    chatID = snapshot.id;
    turnCount = snapshot.turns.length;
    lastQuestion = lastTurn?.question;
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
        if (text) markdown(answer, text, Boolean(turn.answer));
        if (generating && (turn.answer || !snapshot.live)) {
            const status = element("div", answer);
            status.className = "response-status";
            status.setAttribute("role", "status");
            const dots = element("span", status);
            dots.className = "response-status-dots";
            dots.setAttribute("aria-hidden", "true");
            for (let i = 0; i < 3; i++) element("i", dots);
            element("span", status, turn.answer ? "Preparing a new answer" : "Preparing your answer");
        }
        if (!turn.search) drawSources(false);
    }
    // Reveal a newly sent question or a different chat, but never follow an
    // answer that is still arriving: the viewport must stay where it is.
    scroller.scrollTop = changedChat || newTurn ? scroller.scrollHeight : previousOffset;
}
