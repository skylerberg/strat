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

function initializeTabset(tabset, tabsetIndex) {
  const panels = Array.from(tabset.querySelectorAll(":scope > .tab-panel"));
  if (panels.length === 0) {
    return;
  }

  const tablist = document.createElement("div");
  tablist.className = "tabs";
  tablist.setAttribute("role", "tablist");
  if (tabset.dataset.label) {
    tablist.setAttribute("aria-label", tabset.dataset.label);
  }

  const tabs = panels.map((panel, panelIndex) => {
    if (!panel.id) {
      panel.id = `tabset-${tabsetIndex}-panel-${panelIndex}`;
    }
    const heading = panel.querySelector("h3");
    const tab = document.createElement("button");
    tab.type = "button";
    tab.id = `${panel.id}-tab`;
    tab.textContent = heading ? heading.textContent : `Example ${panelIndex + 1}`;
    tab.setAttribute("role", "tab");
    tab.setAttribute("aria-controls", panel.id);
    if (panel.querySelector(".file-rejected")) {
      tab.dataset.tone = "rejected";
    } else if (panel.querySelector(".file-verified")) {
      tab.dataset.tone = "verified";
    }
    panel.setAttribute("role", "tabpanel");
    panel.setAttribute("aria-labelledby", tab.id);
    tablist.append(tab);
    return tab;
  });

  function select(selected) {
    tabs.forEach((tab, index) => {
      const isSelected = index === selected;
      tab.setAttribute("aria-selected", String(isSelected));
      tab.tabIndex = isSelected ? 0 : -1;
      panels[index].hidden = !isSelected;
    });
  }

  tablist.addEventListener("click", (event) => {
    const button = event.target.closest("button");
    const index = tabs.indexOf(button);
    if (index >= 0) {
      select(index);
    }
  });

  tablist.addEventListener("keydown", (event) => {
    const current = tabs.indexOf(document.activeElement);
    const last = tabs.length - 1;
    const next = {
      ArrowRight: current === last ? 0 : current + 1,
      ArrowLeft: current === 0 ? last : current - 1,
      Home: 0,
      End: last,
    }[event.key];
    if (current >= 0 && next !== undefined) {
      event.preventDefault();
      select(next);
      tabs[next].focus();
    }
  });

  tabset.prepend(tablist);
  tabset.classList.add("tabbed");
  select(0);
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

function initializeLanguageComparison() {
  const widget = document.getElementById("language-comparison");
  const svg = document.getElementById("compare-svg");
  const xSelect = document.getElementById("compare-x");
  const ySelect = document.getElementById("compare-y");
  const detail = document.getElementById("compare-detail");
  if (!widget || !svg || !xSelect || !ySelect || !detail) {
    return;
  }

  const dimensions = [
    {
      id: "bugPrevention",
      label: "Bug Prevention",
      summary: "Compile-time elimination of crashes, races, logic bugs, and resource bugs.",
    },
    {
      id: "runtimeSpeed",
      label: "Runtime Speed",
      summary: "Native throughput, predictable memory, and erased runtime checks.",
    },
    {
      id: "buildSpeed",
      label: "Build & Test Speed",
      summary: "Incremental rebuild and test turnaround on large codebases.",
    },
    {
      id: "reviewability",
      label: "Reviewability",
      summary: "How much behavior is guaranteed by signatures and manifests alone.",
    },
    {
      id: "supplyChain",
      label: "Supply Chain Safety",
      summary: "Compile-time capability fencing of third-party dependencies.",
    },
    {
      id: "testDeterminism",
      label: "Test Determinism",
      summary: "Built-in isolation of I/O, clocks, randomness, and concurrency.",
    },
    {
      id: "ecosystem",
      label: "Ecosystem Maturity",
      summary: "Available libraries, IDE tooling, and production track record.",
    },
  ];

  const languages = [
    {
      id: "strat",
      name: "Strat",
      featured: true,
      note: "Proves contracts, termination, cost bounds, and capability grants per signature in a shared code database; pre-1.0 ecosystem.",
      scores: {
        bugPrevention: 9.6,
        runtimeSpeed: 8.6,
        buildSpeed: 8.5,
        reviewability: 9.6,
        supplyChain: 9.5,
        testDeterminism: 9.5,
        ecosystem: 2.0,
      },
    },
    {
      id: "rust",
      name: "Rust",
      featured: false,
      note: "Memory and thread safety at native speed, without built-in effect fencing, cost proofs, or fast incremental builds.",
      scores: {
        bugPrevention: 8.4,
        runtimeSpeed: 9.7,
        buildSpeed: 3.5,
        reviewability: 7.0,
        supplyChain: 3.5,
        testDeterminism: 4.5,
        ecosystem: 8.6,
      },
    },
    {
      id: "go",
      name: "Go",
      featured: false,
      note: "Fast compilation and a mature backend ecosystem; relies on a garbage collector, runtime nil checks, and integration tests.",
      scores: {
        bugPrevention: 5.2,
        runtimeSpeed: 7.3,
        buildSpeed: 9.2,
        reviewability: 6.4,
        supplyChain: 3.2,
        testDeterminism: 5.0,
        ecosystem: 9.2,
      },
    },
    {
      id: "zig",
      name: "Zig",
      featured: false,
      note: "Explicit memory control and fast compilation; leaves aliasing, lifetimes, termination, and effects unchecked.",
      scores: {
        bugPrevention: 6.0,
        runtimeSpeed: 9.7,
        buildSpeed: 7.8,
        reviewability: 5.8,
        supplyChain: 3.5,
        testDeterminism: 5.5,
        ecosystem: 5.2,
      },
    },
    {
      id: "cpp",
      name: "C++",
      featured: false,
      note: "Peak native throughput and vast libraries, paired with undefined behavior and slow clean and incremental builds.",
      scores: {
        bugPrevention: 3.4,
        runtimeSpeed: 10.0,
        buildSpeed: 2.8,
        reviewability: 3.6,
        supplyChain: 2.0,
        testDeterminism: 3.5,
        ecosystem: 9.6,
      },
    },
    {
      id: "typescript",
      name: "TypeScript",
      featured: false,
      note: "Ubiquitous ecosystem with gradual static types; runtime checks, dynamic escapes, and unrestricted package scripts.",
      scores: {
        bugPrevention: 5.6,
        runtimeSpeed: 4.8,
        buildSpeed: 7.2,
        reviewability: 5.5,
        supplyChain: 1.8,
        testDeterminism: 5.2,
        ecosystem: 9.8,
      },
    },
    {
      id: "python",
      name: "Python",
      featured: false,
      note: "Immediate edit-run feedback and broad libraries; catches most errors only when tests execute the failing path.",
      scores: {
        bugPrevention: 2.8,
        runtimeSpeed: 2.2,
        buildSpeed: 9.5,
        reviewability: 3.8,
        supplyChain: 1.8,
        testDeterminism: 4.8,
        ecosystem: 9.8,
      },
    },
    {
      id: "java",
      name: "Java",
      featured: false,
      note: "Strong JIT throughput and enterprise tooling; nulls, unchecked exceptions, and reflection limit static guarantees.",
      scores: {
        bugPrevention: 5.8,
        runtimeSpeed: 7.6,
        buildSpeed: 6.2,
        reviewability: 6.2,
        supplyChain: 3.5,
        testDeterminism: 5.5,
        ecosystem: 9.7,
      },
    },
    {
      id: "ocaml",
      name: "OCaml",
      featured: false,
      note: "Sound type inference and fast compilation; garbage-collected and without built-in verification or capability sandboxing.",
      scores: {
        bugPrevention: 7.6,
        runtimeSpeed: 7.4,
        buildSpeed: 8.8,
        reviewability: 7.5,
        supplyChain: 3.8,
        testDeterminism: 5.8,
        ecosystem: 5.8,
      },
    },
  ];

  const dimensionById = Object.fromEntries(dimensions.map((dimension) => [dimension.id, dimension]));
  const presetButtons = Array.from(widget.querySelectorAll(".compare-presets button"));

  dimensions.forEach((dimension) => {
    const xOption = document.createElement("option");
    xOption.value = dimension.id;
    xOption.textContent = dimension.label;
    xSelect.append(xOption);

    const yOption = document.createElement("option");
    yOption.value = dimension.id;
    yOption.textContent = dimension.label;
    ySelect.append(yOption);
  });

  let activeX = "runtimeSpeed";
  let activeY = "bugPrevention";
  let selectedLanguageId = "strat";
  let isCompact = window.innerWidth < 640;

  xSelect.value = activeX;
  ySelect.value = activeY;

  const chipStrip = document.createElement("div");
  chipStrip.className = "compare-chips";
  chipStrip.setAttribute("role", "group");
  chipStrip.setAttribute("aria-label", "Inspect a language");

  const chipButtons = languages.map((language) => {
    const chip = document.createElement("button");
    chip.type = "button";
    chip.textContent = language.name;
    chip.dataset.language = language.id;
    if (language.featured) {
      chip.className = "featured";
    }
    chip.addEventListener("click", () => {
      selectLanguage(language.id);
    });
    chipStrip.append(chip);
    return chip;
  });
  detail.before(chipStrip);

  const gridLayer = createSvgElement("g", { class: "chart-grid" });
  const axisLayer = createSvgElement("g", { class: "chart-axes" });
  const pointLayer = createSvgElement("g", { class: "chart-points" });
  svg.append(gridLayer, axisLayer, pointLayer);

  const pointNodes = languages.map((language) => {
    const group = createSvgElement("g", {
      class: language.featured ? "chart-point featured" : "chart-point",
      tabindex: "0",
      role: "button",
      "aria-label": language.name,
    });
    if (language.featured) {
      const halo = createSvgElement("circle", { class: "point-halo", r: "13" });
      group.append(halo);
    }
    const hitArea = createSvgElement("circle", { class: "point-hit", r: "18" });
    const dot = createSvgElement("circle", {
      class: "point-dot",
      r: language.featured ? "6.5" : "5",
    });
    const label = createSvgElement("text", { class: "point-label" });
    label.textContent = language.name;
    group.append(hitArea, dot, label);

    group.addEventListener("click", () => {
      selectLanguage(language.id);
    });
    group.addEventListener("mouseenter", () => {
      if (window.matchMedia("(hover: hover)").matches) {
        selectLanguage(language.id);
      }
    });
    group.addEventListener("keydown", (event) => {
      if (event.key === "Enter" || event.key === " ") {
        event.preventDefault();
        selectLanguage(language.id);
      }
    });

    pointLayer.append(group);
    return { language, group, label };
  });

  function computeLayout() {
    const width = isCompact ? 380 : 640;
    const height = isCompact ? 350 : 410;
    const margin = isCompact
      ? { top: 22, right: 24, bottom: 52, left: 48 }
      : { top: 26, right: 34, bottom: 58, left: 66 };
    const plotWidth = width - margin.left - margin.right;
    const plotHeight = height - margin.top - margin.bottom;
    return { width, height, margin, plotWidth, plotHeight };
  }

  function scoreToX(score, layout) {
    return layout.margin.left + ((score - 1) / 9) * layout.plotWidth;
  }

  function scoreToY(score, layout) {
    return layout.margin.top + layout.plotHeight - ((score - 1) / 9) * layout.plotHeight;
  }

  function renderGrid(layout) {
    svg.setAttribute("viewBox", `0 0 ${layout.width} ${layout.height}`);
    gridLayer.replaceChildren();
    axisLayer.replaceChildren();

    const frame = createSvgElement("rect", {
      class: "chart-frame",
      x: layout.margin.left,
      y: layout.margin.top,
      width: layout.plotWidth,
      height: layout.plotHeight,
    });
    gridLayer.append(frame);

    const ticks = [2, 4, 6, 8, 10];
    ticks.forEach((tick) => {
      const x = scoreToX(tick, layout);
      const y = scoreToY(tick, layout);
      gridLayer.append(
        createSvgElement("line", {
          class: tick === 6 ? "grid-line mid" : "grid-line",
          x1: x,
          y1: layout.margin.top,
          x2: x,
          y2: layout.margin.top + layout.plotHeight,
        }),
      );
      gridLayer.append(
        createSvgElement("line", {
          class: tick === 6 ? "grid-line mid" : "grid-line",
          x1: layout.margin.left,
          y1: y,
          x2: layout.margin.left + layout.plotWidth,
          y2: y,
        }),
      );

      const xTickLabel = createSvgElement("text", {
        class: "axis-tick",
        x,
        y: layout.margin.top + layout.plotHeight + 18,
        "text-anchor": "middle",
      });
      xTickLabel.textContent = String(tick);
      axisLayer.append(xTickLabel);

      const yTickLabel = createSvgElement("text", {
        class: "axis-tick",
        x: layout.margin.left - 10,
        y: y + 4,
        "text-anchor": "end",
      });
      yTickLabel.textContent = String(tick);
      axisLayer.append(yTickLabel);
    });

    const xDimension = dimensionById[activeX];
    const yDimension = dimensionById[activeY];

    const xAxisTitle = createSvgElement("text", {
      class: "axis-title",
      x: layout.margin.left + layout.plotWidth / 2,
      y: layout.height - 12,
      "text-anchor": "middle",
    });
    xAxisTitle.textContent = `${xDimension.label} →`;
    axisLayer.append(xAxisTitle);

    const yAxisTitle = createSvgElement("text", {
      class: "axis-title",
      x: 16,
      y: layout.margin.top + layout.plotHeight / 2,
      "text-anchor": "middle",
      transform: `rotate(-90 16 ${layout.margin.top + layout.plotHeight / 2})`,
    });
    yAxisTitle.textContent = `${yDimension.label} →`;
    axisLayer.append(yAxisTitle);
  }

  function resolveLabelOffsets(positions, layout) {
    const characterWidth = isCompact ? 6.4 : 7.0;
    const labelHeight = isCompact ? 14 : 15;
    const placedBoxes = [];

    positions.forEach((position) => {
      const labelWidth = position.language.name.length * characterWidth + 8;
      const preferLeft = position.x > layout.margin.left + layout.plotWidth * 0.78;
      const candidates = preferLeft
        ? [
            { dx: -10, dy: 4, anchor: "end" },
            { dx: -10, dy: -11, anchor: "end" },
            { dx: -10, dy: 18, anchor: "end" },
            { dx: 10, dy: 4, anchor: "start" },
          ]
        : [
            { dx: 10, dy: 4, anchor: "start" },
            { dx: 10, dy: -11, anchor: "start" },
            { dx: 10, dy: 18, anchor: "start" },
            { dx: -10, dy: 4, anchor: "end" },
            { dx: -10, dy: -11, anchor: "end" },
            { dx: 0, dy: -14, anchor: "middle" },
            { dx: 0, dy: 21, anchor: "middle" },
          ];

      let chosen = candidates[0];
      let lowestOverlap = Infinity;

      for (const candidate of candidates) {
        const left =
          candidate.anchor === "end"
            ? position.x + candidate.dx - labelWidth
            : candidate.anchor === "middle"
              ? position.x + candidate.dx - labelWidth / 2
              : position.x + candidate.dx;
        const right = left + labelWidth;
        const top = position.y + candidate.dy - labelHeight + 3;
        const bottom = top + labelHeight;

        let overlapPenalty = 0;
        if (left < layout.margin.left + 2) {
          overlapPenalty += (layout.margin.left + 2 - left) * 5;
        }
        if (right > layout.margin.left + layout.plotWidth - 2) {
          overlapPenalty += (right - (layout.margin.left + layout.plotWidth - 2)) * 5;
        }
        if (top < layout.margin.top + 2) {
          overlapPenalty += (layout.margin.top + 2 - top) * 5;
        }
        if (bottom > layout.margin.top + layout.plotHeight - 2) {
          overlapPenalty += (bottom - (layout.margin.top + layout.plotHeight - 2)) * 5;
        }

        placedBoxes.forEach((box) => {
          const overlapX = Math.max(0, Math.min(right, box.right) - Math.max(left, box.left));
          const overlapY = Math.max(0, Math.min(bottom, box.bottom) - Math.max(top, box.top));
          overlapPenalty += overlapX * overlapY;
        });

        positions.forEach((other) => {
          if (other === position) {
            return;
          }
          const nearX = Math.max(left, Math.min(other.x, right));
          const nearY = Math.max(top, Math.min(other.y, bottom));
          const distanceSquared = (other.x - nearX) ** 2 + (other.y - nearY) ** 2;
          if (distanceSquared < 100) {
            overlapPenalty += (100 - distanceSquared) * 3;
          }
        });

        if (overlapPenalty < lowestOverlap) {
          lowestOverlap = overlapPenalty;
          chosen = candidate;
        }
        if (overlapPenalty === 0) {
          break;
        }
      }

      const finalLeft =
        chosen.anchor === "end"
          ? position.x + chosen.dx - labelWidth
          : chosen.anchor === "middle"
            ? position.x + chosen.dx - labelWidth / 2
            : position.x + chosen.dx;
      placedBoxes.push({
        left: finalLeft,
        right: finalLeft + labelWidth,
        top: position.y + chosen.dy - labelHeight + 3,
        bottom: position.y + chosen.dy + 3,
      });
      position.offset = chosen;
    });
  }

  function renderPoints(layout) {
    const positions = pointNodes.map((node) => ({
      node,
      language: node.language,
      x: scoreToX(node.language.scores[activeX], layout),
      y: scoreToY(node.language.scores[activeY], layout),
      offset: { dx: 10, dy: 4, anchor: "start" },
    }));

    resolveLabelOffsets(positions, layout);

    positions.forEach((position) => {
      const isSelected = position.language.id === selectedLanguageId;
      position.node.group.style.transform = `translate(${position.x.toFixed(1)}px, ${position.y.toFixed(1)}px)`;
      position.node.group.classList.toggle("selected", isSelected);
      position.node.group.setAttribute(
        "aria-label",
        `${position.language.name}: ${dimensionById[activeX].label} ${position.language.scores[activeX]} of 10, ${dimensionById[activeY].label} ${position.language.scores[activeY]} of 10`,
      );
      position.node.label.setAttribute("x", String(position.offset.dx));
      position.node.label.setAttribute("y", String(position.offset.dy));
      position.node.label.setAttribute("text-anchor", position.offset.anchor);
    });
  }

  function renderDetail() {
    const language = languages.find((item) => item.id === selectedLanguageId) || languages[0];
    const xDimension = dimensionById[activeX];
    const yDimension = dimensionById[activeY];
    const xScore = language.scores[activeX];
    const yScore = language.scores[activeY];

    detail.replaceChildren();

    const header = document.createElement("div");
    header.className = "compare-detail-head";

    const name = document.createElement("strong");
    name.textContent = language.name;
    header.append(name);

    const note = document.createElement("p");
    note.className = "compare-detail-note";
    note.textContent = language.note;

    const metrics = document.createElement("div");
    metrics.className = "compare-metrics";

    const pairs = [
      { label: xDimension.label, score: xScore },
      { label: yDimension.label, score: yScore },
    ];
    pairs.forEach((pair) => {
      const row = document.createElement("div");
      row.className = "compare-metric";

      const meta = document.createElement("div");
      meta.className = "compare-metric-meta";
      const metricLabel = document.createElement("span");
      metricLabel.textContent = pair.label;
      const metricValue = document.createElement("span");
      metricValue.className = "compare-metric-score";
      metricValue.textContent = `${pair.score.toFixed(1)} / 10`;
      meta.append(metricLabel, metricValue);

      const track = document.createElement("div");
      track.className = "compare-bar-track";
      const fill = document.createElement("div");
      fill.className = language.featured ? "compare-bar-fill featured" : "compare-bar-fill";
      fill.style.width = `${pair.score * 10}%`;
      track.append(fill);

      row.append(meta, track);
      metrics.append(row);
    });

    detail.append(header, note, metrics);

    chipButtons.forEach((chip) => {
      chip.setAttribute("aria-pressed", String(chip.dataset.language === language.id));
    });
  }

  function syncPresets() {
    presetButtons.forEach((button) => {
      const matches = button.dataset.x === activeX && button.dataset.y === activeY;
      button.setAttribute("aria-pressed", String(matches));
    });
  }

  function renderAll() {
    const layout = computeLayout();
    renderGrid(layout);
    renderPoints(layout);
    renderDetail();
    syncPresets();
  }

  function selectLanguage(languageId) {
    selectedLanguageId = languageId;
    renderPoints(computeLayout());
    renderDetail();
  }

  xSelect.addEventListener("change", () => {
    activeX = xSelect.value;
    renderAll();
  });

  ySelect.addEventListener("change", () => {
    activeY = ySelect.value;
    renderAll();
  });

  presetButtons.forEach((button) => {
    button.addEventListener("click", () => {
      activeX = button.dataset.x;
      activeY = button.dataset.y;
      xSelect.value = activeX;
      ySelect.value = activeY;
      renderAll();
    });
  });

  window.addEventListener("resize", () => {
    const nextCompact = window.innerWidth < 640;
    if (nextCompact !== isCompact) {
      isCompact = nextCompact;
      renderAll();
    }
  });

  renderAll();
}

document.querySelectorAll("pre.command, pre.commands").forEach(addCopyButton);
document.querySelectorAll(".tabset").forEach(initializeTabset);
trackGuideContents();
initializeLanguageComparison();
