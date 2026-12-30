function addCopyButton(commandBlock) {
  const button = document.createElement("button");
  button.type = "button";
  button.className = "copy";
  button.textContent = "Copy";
  button.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(commandBlock.textContent.trim());
      button.textContent = "Copied";
    } catch {
      button.textContent = "Select and copy";
    }
    setTimeout(() => {
      button.textContent = "Copy";
    }, 2000);
  });
  commandBlock.parentElement.append(button);
}

function trackGuideContents() {
  const contents = document.querySelector(".contents");
  if (!contents || typeof IntersectionObserver === "undefined") {
    return;
  }

  const links = Array.from(contents.querySelectorAll('a[href^="#"]'));
  const targets = links
    .map((link) => {
      const targetId = link.getAttribute("href").slice(1);
      const heading = document.getElementById(targetId);
      return heading ? { link, heading } : null;
    })
    .filter(Boolean);

  if (targets.length === 0) {
    return;
  }

  function setCurrent(activeLink) {
    links.forEach((link) => {
      if (link === activeLink) {
        link.setAttribute("aria-current", "true");
      } else {
        link.removeAttribute("aria-current");
      }
    });
  }

  const observer = new IntersectionObserver(
    (entries) => {
      const visible = entries.find((entry) => entry.isIntersecting);
      if (visible) {
        const match = targets.find((item) => item.heading === visible.target);
        if (match) {
          setCurrent(match.link);
        }
      }
    },
    { rootMargin: "-15% 0px -75% 0px", threshold: 0 },
  );

  targets.forEach((item) => observer.observe(item.heading));
}

function createSvgElement(tagName, attributes) {
  const element = document.createElementNS("http://www.w3.org/2000/svg", tagName);
  Object.entries(attributes).forEach(([key, value]) => {
    element.setAttribute(key, String(value));
  });
  return element;
}

async function initializeGiraffe(image) {
  const happyMilliseconds = 1900;
  const response = await fetch(image.src);
  if (!response.ok) {
    return;
  }
  const button = document.createElement("button");
  button.type = "button";
  button.className = "giraffe";
  button.setAttribute("aria-label", `${image.alt}. Pet the giraffe`);
  button.innerHTML = await response.text();
  let calmTimer;
  button.addEventListener("click", () => {
    clearTimeout(calmTimer);
    button.classList.remove("is-happy");
    void button.offsetWidth;
    button.classList.add("is-happy");
    calmTimer = setTimeout(() => button.classList.remove("is-happy"), happyMilliseconds);
  });
  image.replaceWith(button);
}

function initializeTour(stage) {
  const file = stage.querySelector(".file");
  const lines = Array.from(file.querySelectorAll("pre code > span"));
  const notes = Array.from(stage.querySelectorAll(".tour-note"));
  const leaders = createSvgElement("svg", { class: "tour-leaders", "aria-hidden": "true" });
  const diagramQuery = window.matchMedia("(min-width: 1180px)");
  let active = null;

  function findLine(code) {
    const index = lines.findIndex((line) => line.textContent.includes(code));
    if (index < 0) {
      throw new Error(`No line of the tour contains ${code}`);
    }
    return index;
  }

  const callouts = notes.map((note, index) => {
    const first = findLine(note.dataset.code);
    const last = note.dataset.through ? findLine(note.dataset.through) : first;
    const calledOut = lines.slice(first, last + 1);
    const line = lines[first];
    const isLeft = index % 2 === 0;
    const leader = createSvgElement("g", {});
    const path = createSvgElement("path", {});
    const dot = createSvgElement("circle", { r: 2.5 });
    leader.append(path, dot);
    leaders.append(leader);
    calledOut.forEach((element) => {
      element.classList.add("tour-line");
      element.style.setProperty("--mark-start", `${element.textContent.search(/\S/) - 0.5}ch`);
    });
    note.classList.add(isLeft ? "is-left" : "is-right");
    return { note, line, calledOut, isLeft, leader, path, dot };
  });
  stage.append(leaders);

  function activate(callout) {
    if (callout === active) {
      return;
    }
    active = callout;
    callouts.forEach((candidate) => {
      [candidate.note, ...candidate.calledOut, candidate.leader].forEach((element) => {
        element.classList.toggle("is-active", candidate === callout);
      });
    });
  }

  function textBounds(line) {
    const range = document.createRange();
    range.selectNodeContents(line);
    const bounds = range.getBoundingClientRect();
    const text = line.textContent;
    const indentation = text.length - text.trimStart().length;
    return {
      left: bounds.left + (bounds.width * indentation) / text.length,
      right: bounds.right,
      middle: bounds.top + bounds.height / 2,
    };
  }

  function placeNotes(side, stageHeight, stageTop) {
    const gap = 22;
    const titleMiddle = 11;
    const placements = side.map(({ note, line }) => ({
      note,
      height: note.offsetHeight,
      top: textBounds(line).middle - stageTop - titleMiddle,
    }));
    placements.forEach((placement, index) => {
      const previous = placements[index - 1];
      const minimum = previous ? previous.top + previous.height + gap : 0;
      placement.top = Math.max(placement.top, minimum);
    });
    placements.reduceRight((limit, placement) => {
      placement.top = Math.min(placement.top, limit - placement.height);
      return placement.top - gap;
    }, stageHeight);
    placements.forEach(({ note, top }) => {
      note.style.top = `${top}px`;
    });
  }

  function layoutDiagram() {
    const stageBounds = stage.getBoundingClientRect();
    const fileBounds = file.getBoundingClientRect();
    const margin = fileBounds.left - stageBounds.left;
    const noteWidth = Math.min(margin - 56, 300);
    stage.style.setProperty("--note-width", `${noteWidth}px`);
    placeNotes(callouts.filter(({ isLeft }) => isLeft), fileBounds.height, stageBounds.top);
    placeNotes(callouts.filter(({ isLeft }) => !isLeft), fileBounds.height, stageBounds.top);

    callouts.forEach(({ note, line, isLeft, path, dot }) => {
      const text = textBounds(line);
      const direction = isLeft ? -1 : 1;
      const x = (isLeft ? text.left : text.right) - stageBounds.left + direction * 8;
      const y = text.middle - stageBounds.top;
      const edge = (isLeft ? fileBounds.left : fileBounds.right) - stageBounds.left;
      const noteBounds = note.getBoundingClientRect();
      const noteEdge = (isLeft ? noteBounds.right : noteBounds.left) - stageBounds.left - direction * 10;
      const noteY = noteBounds.top - stageBounds.top + 11;
      path.setAttribute("d", `M${x} ${y}H${edge + direction * 6}L${noteEdge - direction * 10} ${noteY}H${noteEdge}`);
      dot.setAttribute("cx", x);
      dot.setAttribute("cy", y);
    });
  }

  function followScroll() {
    const codeBottom = file.getBoundingClientRect().bottom;
    const readingLine = codeBottom + (window.innerHeight - codeBottom) * 0.35;
    const fadeDistance = window.innerHeight - readingLine;
    let current = callouts[0];
    callouts.forEach((callout) => {
      const distance = callout.note.getBoundingClientRect().top - readingLine;
      const visibility = 1 - Math.min(Math.max(distance / fadeDistance, 0), 1);
      callout.note.style.setProperty("--visibility", visibility.toFixed(2));
      if (distance <= 0) {
        current = callout;
      }
    });
    activate(current);
  }

  function update() {
    const isDiagram = diagramQuery.matches;
    if (stage.classList.contains("tour-diagram") !== isDiagram) {
      activate(null);
    }
    stage.classList.toggle("tour-diagram", isDiagram);
    stage.classList.toggle("tour-scroll", !isDiagram);
    leaders.style.display = isDiagram ? "" : "none";
    if (isDiagram) {
      layoutDiagram();
    } else {
      followScroll();
    }
  }

  callouts.forEach((callout) => {
    [callout.note, ...callout.calledOut].forEach((element) => {
      element.addEventListener("pointerenter", () => diagramQuery.matches && activate(callout));
      element.addEventListener("pointerleave", () => diagramQuery.matches && activate(null));
    });
  });
  window.addEventListener("scroll", () => diagramQuery.matches || followScroll(), { passive: true });
  new ResizeObserver(update).observe(stage);
  window.addEventListener("resize", update);
  document.fonts.ready.then(update);
}

function initializeTree(tree) {
  const svg = tree.querySelector("svg");
  const [rebuiltCount, reusedCount] = tree.querySelectorAll(".tree-count text:first-child");
  const edges = Array.from(tree.querySelectorAll(".tree-edge"));
  const nodes = Array.from(tree.querySelectorAll(".tree-node"), (circle) => ({
    circle,
    edge: circle.dataset.parent === undefined ? null : edges.shift(),
    children: [],
    x: circle.cx.baseVal.value,
    y: circle.cy.baseVal.value,
  }));
  nodes.forEach((node) => {
    if (node.edge) {
      nodes[node.circle.dataset.parent].children.push(node);
    }
  });
  let changed = nodes.find(({ circle }) => circle.classList.contains("is-changed"));

  function collectDependents(node, distance, distances) {
    distances.set(node, distance);
    node.children.forEach((child) => collectDependents(child, distance + 1, distances));
    return distances;
  }

  function change(node) {
    changed = node;
    const distances = collectDependents(node, 0, new Map());
    nodes.forEach((candidate) => {
      const { circle, edge } = candidate;
      const isRebuilt = distances.has(candidate);
      circle.classList.toggle("is-rebuilt", isRebuilt);
      circle.classList.toggle("is-changed", candidate === node);
      circle.style.setProperty("--distance", distances.get(candidate) ?? 0);
      edge?.classList.toggle("is-rebuilt", isRebuilt && candidate !== node);
      edge?.style.setProperty("--distance", distances.get(candidate) ?? 0);
    });
    rebuiltCount.textContent = distances.size;
    reusedCount.textContent = nodes.length - distances.size;
  }

  function changeNearest(event) {
    const reach = 60;
    const pointer = new DOMPoint(event.clientX, event.clientY).matrixTransform(
      svg.getScreenCTM().inverse(),
    );
    const distanceTo = (node) => Math.hypot(node.x - pointer.x, node.y - pointer.y);
    const nearest = nodes.reduce((best, node) =>
      distanceTo(node) < distanceTo(best) ? node : best,
    );
    if (nearest !== changed && distanceTo(nearest) < reach) {
      change(nearest);
    }
  }

  svg.addEventListener("click", changeNearest);
  svg.addEventListener("pointermove", (event) => {
    if (event.pointerType === "mouse") {
      changeNearest(event);
    }
  });
  tree.classList.add("is-interactive");
}

async function initializeLanguageComparison() {
  const widget = document.getElementById("language-comparison");
  if (!widget) {
    return;
  }
  const button = document.getElementById("compare-button");
  const listbox = document.getElementById("compare-options");
  const body = document.getElementById("compare-body");
  const list = document.getElementById("compare-rows");
  const detail = document.getElementById("compare-detail");
  const response = await fetch("/comparison.json");
  const { dimensions, languages } = await response.json();
  let selected = 0;
  let highlighted = 0;
  let expandedRow = null;
  const slidesOver = window.matchMedia("(max-width: 860px)");
  const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)");

  function createElement(tagName, className, textContent = "") {
    const element = document.createElement(tagName);
    element.className = className;
    element.textContent = textContent;
    return element;
  }

  function createLogo(url, color) {
    const logo = createElement("span", "compare-logo");
    logo.style.setProperty("--logo", `url("${url}")`);
    logo.style.setProperty("--logo-color", color);
    return logo;
  }

  function languageLogo({ id, color }) {
    return createLogo(`/languages/${id}.svg`, color);
  }

  function languageLabel(language) {
    const label = createElement("span", "compare-language");
    label.append(languageLogo(language), language.name);
    return label;
  }

  function createBar(logo) {
    const line = createElement("span", "compare-line");
    const bar = createElement("span", "compare-bar");
    line.append(logo, bar);
    return { line, bar };
  }

  function showScore({ bar }, score) {
    bar.style.setProperty("--score", String(score / 10));
  }

  function createParagraph(text) {
    const paragraph = document.createElement("p");
    text.split("`").forEach((part, index) => {
      paragraph.append(index % 2 === 0 ? part : createElement("code", "", part));
    });
    return paragraph;
  }

  function createArgument(label, paragraphs) {
    const section = createElement("section", "compare-argument");
    const heading = document.createElement("h4");
    heading.append(label);
    section.append(heading, ...paragraphs.map(createParagraph));
    return section;
  }

  function stratLabel() {
    const label = createElement("span", "compare-language");
    label.append(createLogo("/giraffe.svg", "var(--white)"), "Strat");
    return label;
  }

  const rows = dimensions.map((dimension) => {
    const item = document.createElement("li");
    const toggle = createElement("button", "compare-row");
    toggle.type = "button";
    toggle.setAttribute("aria-expanded", "false");
    toggle.setAttribute("aria-controls", detail.id);
    const label = createElement("strong", "compare-label", dimension.label);
    const strat = createBar(createLogo("/giraffe.svg", "var(--white)"));
    const other = createBar(languageLogo(languages[0]));
    strat.bar.classList.add("is-strat");
    showScore(strat, dimension.score);
    const bars = createElement("span", "compare-bars");
    bars.setAttribute("role", "img");
    bars.append(strat.line, other.line);
    toggle.append(label, bars, createElement("span", "chevron"));
    item.append(toggle);
    list.append(item);
    const row = { dimension, toggle, bars, other };
    toggle.addEventListener("click", () => (row === expandedRow ? collapse() : expand(row)));
    return row;
  });

  function renderDetail() {
    const { dimension } = expandedRow;
    const language = languages[selected];
    const content = createElement("div", "compare-detail-content");
    const back = createElement("button", "compare-back");
    back.type = "button";
    back.setAttribute("aria-label", "Back to the chart");
    back.append(createElement("span", "chevron"));
    back.addEventListener("click", collapse);
    const header = createElement("header", "");
    header.append(back, createElement("h3", "", dimension.label));
    const strat = createArgument(stratLabel(), dimension.details);
    if (dimension.example) {
      const example = document.createElement("pre");
      example.append(createElement("code", "", dimension.example));
      strat.append(example);
    }
    content.append(
      header,
      strat,
      createArgument(languageLabel(language), [language.details[dimension.id]]),
    );
    detail.replaceChildren(content);
  }

  function markExpanded() {
    rows.forEach((row) => {
      row.toggle.setAttribute("aria-expanded", String(row === expandedRow));
    });
    body.classList.toggle("is-expanded", expandedRow !== null);
  }

  function expand(row) {
    expandedRow = row;
    renderDetail();
    detail.hidden = false;
    void body.offsetWidth;
    markExpanded();
    if (slidesOver.matches) {
      detail.querySelector(".compare-back").focus({ preventScroll: true });
      if (widget.getBoundingClientRect().top < 0) {
        widget.scrollIntoView();
      }
    }
  }

  function collapse() {
    const { toggle } = expandedRow;
    expandedRow = null;
    markExpanded();
    toggle.focus({ preventScroll: true });
    if (reducedMotion.matches) {
      detail.hidden = true;
    }
  }

  body.addEventListener("transitionend", (event) => {
    if (event.target === body && expandedRow === null) {
      detail.hidden = true;
    }
  });
  body.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && expandedRow !== null) {
      collapse();
    }
  });

  function compareWith(language) {
    rows.forEach(({ dimension, bars, other }) => {
      other.line.firstChild.replaceWith(languageLogo(language));
      const score = language.scores[dimension.id];
      const leader = score > dimension.score ? language.name : "Strat";
      showScore(other, score);
      bars.setAttribute("aria-label", `${leader} leads`);
    });
    widget.style.setProperty("--other-color", language.color);
    if (expandedRow !== null) {
      renderDetail();
    }
  }

  const options = languages.map((language, index) => {
    const option = createElement("li", "compare-option");
    option.id = `compare-option-${language.id}`;
    option.setAttribute("role", "option");
    option.append(languageLabel(language));
    option.addEventListener("pointermove", () => highlight(index));
    option.addEventListener("click", () => {
      select(index);
      close();
    });
    listbox.append(option);
    return option;
  });
  function highlight(index) {
    highlighted = index;
    options.forEach((option, optionIndex) => {
      option.classList.toggle("is-highlighted", optionIndex === index);
    });
    listbox.setAttribute("aria-activedescendant", options[index].id);
  }

  function select(index) {
    selected = index;
    options.forEach((option, optionIndex) => {
      option.setAttribute("aria-selected", String(optionIndex === index));
    });
    button.replaceChildren(languageLabel(languages[index]));
    button.setAttribute("aria-label", `Compare Strat with ${languages[index].name}`);
    compareWith(languages[index]);
  }

  function open() {
    listbox.hidden = false;
    button.setAttribute("aria-expanded", "true");
    highlight(selected);
    listbox.focus({ preventScroll: true });
  }

  function close() {
    listbox.hidden = true;
    button.setAttribute("aria-expanded", "false");
    button.focus({ preventScroll: true });
  }

  button.addEventListener("click", open);
  button.addEventListener("keydown", (event) => {
    if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault();
      open();
    }
  });
  listbox.addEventListener("keydown", (event) => {
    const last = options.length - 1;
    const next = {
      ArrowDown: Math.min(highlighted + 1, last),
      ArrowUp: Math.max(highlighted - 1, 0),
      Home: 0,
      End: last,
    }[event.key];
    if (next !== undefined) {
      event.preventDefault();
      highlight(next);
    } else if (event.key === "Enter" || event.key === " ") {
      event.preventDefault();
      select(highlighted);
      close();
    } else if (event.key === "Escape") {
      close();
    } else if (event.key.length === 1) {
      const match = languages.findIndex(({ name }) =>
        name.toLowerCase().startsWith(event.key.toLowerCase()),
      );
      if (match >= 0) {
        highlight(match);
      }
    }
  });
  listbox.addEventListener("focusout", () => {
    listbox.hidden = true;
    button.setAttribute("aria-expanded", "false");
  });
  select(selected);
}

function initializeTourBrowser(browser) {
  const tabs = Array.from(browser.querySelectorAll('[role="tab"]'));
  if (tabs.length === 0) {
    return;
  }

  function activate(index, focusTab = false) {
    tabs.forEach((tab, tabIndex) => {
      const isSelected = tabIndex === index;
      tab.setAttribute("aria-selected", String(isSelected));
      tab.tabIndex = isSelected ? 0 : -1;
      const panel = document.getElementById(tab.getAttribute("aria-controls"));
      if (panel) {
        panel.hidden = !isSelected;
      }
    });
    if (focusTab) {
      tabs[index].focus();
    }
  }

  tabs.forEach((tab, index) => {
    tab.addEventListener("click", () => activate(index));
    tab.addEventListener("keydown", (event) => {
      const last = tabs.length - 1;
      const next = {
        ArrowDown: index === last ? 0 : index + 1,
        ArrowRight: index === last ? 0 : index + 1,
        ArrowUp: index === 0 ? last : index - 1,
        ArrowLeft: index === 0 ? last : index - 1,
        Home: 0,
        End: last,
      }[event.key];
      if (next !== undefined) {
        event.preventDefault();
        activate(next, true);
      }
    });
  });
}

document.querySelectorAll("pre.command, pre.commands").forEach(addCopyButton);
trackGuideContents();
initializeLanguageComparison();
document.querySelectorAll(".tour-browser").forEach(initializeTourBrowser);
document.querySelectorAll(".tour-stage").forEach(initializeTour);
document.querySelectorAll(".hero > p img").forEach(initializeGiraffe);
document.querySelectorAll(".tree").forEach(initializeTree);
