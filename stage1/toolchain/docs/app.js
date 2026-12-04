(() => {
  const SVG_NS = "http://www.w3.org/2000/svg";
  const data = window.DOC_DATA;
  const app = document.getElementById("app");
  const breadcrumbs = document.getElementById("breadcrumbs");
  const findInput = document.getElementById("find");
  const searchList = document.getElementById("search-list");
  const stdToggleWrap = document.getElementById("std-toggle-wrap");
  const stdToggle = document.getElementById("show-standard");

  const packageMap = new Map(data.packages.map((pkg) => [pkg.name, pkg]));
  const moduleMap = new Map(data.modules.map((mod) => [mod.path, mod]));
  const symbolIndex = new Map();
  for (const mod of data.modules) {
    const byName = new Map();
    for (const item of mod.interface_items) {
      if (!byName.has(item.name)) byName.set(item.name, item);
    }
    symbolIndex.set(mod.path, byName);
  }
  const packageNames = data.packages.map((pkg) => pkg.name);
  const compareNames = (a, b) => a.localeCompare(b);

  const kindSlug = (kind) => {
    if (kind === "opaque type") return "opaque";
    return kind;
  };

  const packageColorClass = (pkgName) => {
    if (!pkgName || pkgName === "standard") return "pkg-std";
    const index = packageNames.indexOf(pkgName);
    if (index < 0) return "pkg-std";
    return `pkg-${index % 13}`;
  };

  const modulePackageName = (modPath) => {
    const mod = moduleMap.get(modPath);
    if (mod) return mod.package_name;
    const dot = modPath.indexOf(".");
    return dot >= 0 ? modPath.slice(0, dot) : modPath;
  };

  const moduleShortLabel = (modPath, pkgName) => {
    const prefix = `${pkgName}.`;
    return modPath.startsWith(prefix) ? modPath.slice(prefix.length) : modPath;
  };

  const escapeHtml = (text) =>
    String(text).replace(/[&<>"]/g, (ch) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[ch]);

  const moduleEdgeWeight = (sourcePath, targetPath) => {
    const sourceMod = moduleMap.get(sourcePath);
    if (!sourceMod) return 0;
    const entry = sourceMod.uses.find((item) => item.module_path === targetPath);
    return entry ? entry.symbols.length : 0;
  };

  const moduleConnections = (mod) => {
    const targets = new Set(mod.imports);
    for (const entry of mod.uses) targets.add(entry.module_path);
    return [...targets].sort(compareNames);
  };

  const moduleDependentsMap = new Map(data.modules.map((mod) => [mod.path, new Set()]));
  for (const mod of data.modules) {
    for (const target of moduleConnections(mod)) {
      if (!moduleDependentsMap.has(target)) moduleDependentsMap.set(target, new Set());
      moduleDependentsMap.get(target).add(mod.path);
    }
  }

  const populateSearch = () => {
    const options = [];
    for (const pkg of [...data.packages].sort((a, b) => compareNames(a.name, b.name))) {
      options.push(`<option value="package:${escapeHtml(pkg.name)}">${escapeHtml(pkg.name)} (package)</option>`);
    }
    for (const mod of [...data.modules].sort((a, b) => compareNames(a.path, b.path))) {
      options.push(`<option value="${escapeHtml(mod.path)}">${escapeHtml(mod.path)} (module)</option>`);
    }
    searchList.innerHTML = options.join("");
  };

  findInput.addEventListener("change", () => {
    const raw = findInput.value.trim();
    if (!raw) return;
    if (raw.startsWith("package:")) {
      const name = raw.slice(8);
      if (packageMap.has(name)) {
        location.hash = `#/package/${encodeURIComponent(name)}`;
        findInput.value = "";
        return;
      }
    }
    if (moduleMap.has(raw)) {
      location.hash = `#/module/${encodeURIComponent(raw)}`;
      findInput.value = "";
      return;
    }
    if (packageMap.has(raw)) {
      location.hash = `#/package/${encodeURIComponent(raw)}`;
      findInput.value = "";
    }
  });

  const findReachable = (start, adjacency) => {
    const seen = new Set();
    const stack = [start];
    while (stack.length > 0) {
      const current = stack.pop();
      for (const next of adjacency.get(current) ?? []) {
        if (!seen.has(next)) {
          seen.add(next);
          stack.push(next);
        }
      }
    }
    return seen;
  };

  const vizPromise = typeof Viz !== "undefined" ? Viz.instance() : null;
  let renderGeneration = 0;

  const escapeDot = (text) =>
    String(text).replace(/\\/g, "\\\\").replace(/"/g, '\\"').replace(/\n/g, "\\n");

  const reduceEdgesForLayout = (nodes, validEdges) => {
    const adj = new Map(nodes.map((node) => [node.id, new Set()]));
    for (const edge of validEdges) adj.get(edge.source)?.add(edge.target);
    const canReachWithoutDirect = (start, target) => {
      const seen = new Set();
      const stack = [];
      for (const next of adj.get(start) ?? []) {
        if (next !== target) {
          seen.add(next);
          stack.push(next);
        }
      }
      while (stack.length > 0) {
        const current = stack.pop();
        if (current === target) return true;
        for (const next of adj.get(current) ?? []) {
          if (!seen.has(next)) {
            seen.add(next);
            stack.push(next);
          }
        }
      }
      return false;
    };
    return validEdges.filter((edge) => !canReachWithoutDirect(edge.source, edge.target));
  };

  const buildDotParts = (nodes, edges, isPackageGraph, fontPx = 10) => {
    const nodeMap = new Map(nodes.map((node) => [node.id, node]));
    const validEdges = edges.filter(
      (edge) => edge.source !== edge.target && nodeMap.has(edge.source) && nodeMap.has(edge.target),
    );
    const idToDot = new Map();
    const dotToNode = new Map();
    nodes.forEach((node, index) => {
      const dotId = `n${index}`;
      idToDot.set(node.id, dotId);
      dotToNode.set(dotId, node);
    });

    const nodeLines = nodes.map((node) => {
      const dotId = idToDot.get(node.id);
      const labelText = node.sublabel ? `${node.label}\n${node.sublabel}` : node.label;
      const maxChars = Math.max(node.label.length, node.sublabel ? node.sublabel.length : 0);
      const widthInches = Math.max(0.55, (maxChars * fontPx * 0.66 + fontPx * 1.5) / 72).toFixed(2);
      const heightInches = ((node.sublabel ? fontPx * 3.1 : fontPx * 2.0) / 72).toFixed(2);
      const tooltipText = node.tooltip ?? node.id;
      return `  "${dotId}" [label="${escapeDot(labelText)}", width=${widthInches}, height=${heightInches}, tooltip="${escapeDot(tooltipText)}"];`;
    });

    const showEdgeLabels = isPackageGraph || validEdges.length <= 40;
    const formatEdge = (edge) => {
      const fromDot = idToDot.get(edge.source);
      const toDot = idToDot.get(edge.target);
      const attrs = [];
      if (showEdgeLabels && edge.label) attrs.push(`label=" ${escapeDot(edge.label)}"`);
      if (edge.strokeWidth) attrs.push(`penwidth=${edge.strokeWidth.toFixed(2)}`);
      const attrStr = attrs.length > 0 ? ` [${attrs.join(", ")}]` : "";
      return `  "${fromDot}" -> "${toDot}"${attrStr};`;
    };

    return { idToDot, dotToNode, validEdges, nodeLines, formatEdge };
  };

  const measureNode = (node) => {
    const charWidth = 6.2;
    const labelLen = node.label.length;
    const subLen = node.sublabel ? node.sublabel.length : 0;
    const width = Math.max(
      node.sublabel ? 72 : 44,
      Math.ceil(Math.max(labelLen, subLen * 0.85) * charWidth + 14),
    );
    const height = node.sublabel ? 32 : 20;
    return { width, height };
  };

  const computeFallbackLayout = (nodes, edges) => {
    const nodeMap = new Map(nodes.map((node) => [node.id, node]));
    const outAdj = new Map(nodes.map((node) => [node.id, []]));
    const inAdj = new Map(nodes.map((node) => [node.id, []]));
    const validEdges = edges.filter(
      (edge) => edge.source !== edge.target && nodeMap.has(edge.source) && nodeMap.has(edge.target),
    );

    for (const edge of validEdges) {
      outAdj.get(edge.source).push(edge.target);
      inAdj.get(edge.target).push(edge.source);
    }

    const state = new Map();
    const dagOut = new Map(nodes.map((node) => [node.id, []]));
    const dagIn = new Map(nodes.map((node) => [node.id, []]));

    const dfs = (id) => {
      state.set(id, 1);
      for (const target of outAdj.get(id)) {
        if (state.get(target) === 1) {
          dagOut.get(target).push(id);
          dagIn.get(id).push(target);
        } else {
          dagOut.get(id).push(target);
          dagIn.get(target).push(id);
          if (!state.has(target)) dfs(target);
        }
      }
      state.set(id, 2);
    };

    const sortedRoots = [...nodes].sort((a, b) => {
      const diff = inAdj.get(a.id).length - inAdj.get(b.id).length;
      return diff !== 0 ? diff : compareNames(a.id, b.id);
    });
    for (const node of sortedRoots) {
      if (!state.has(node.id)) dfs(node.id);
    }

    const indegree = new Map(nodes.map((node) => [node.id, dagIn.get(node.id).length]));
    const layerOf = new Map(nodes.map((node) => [node.id, 0]));
    const queue = [];
    for (const node of sortedRoots) {
      if (indegree.get(node.id) === 0) queue.push(node.id);
    }
    let head = 0;
    while (head < queue.length) {
      const current = queue[head++];
      const nextLayer = layerOf.get(current) + 1;
      for (const target of dagOut.get(current)) {
        if (nextLayer > layerOf.get(target)) layerOf.set(target, nextLayer);
        const remaining = indegree.get(target) - 1;
        indegree.set(target, remaining);
        if (remaining === 0) queue.push(target);
      }
    }

    let maxLayer = 0;
    for (const layer of layerOf.values()) {
      if (layer > maxLayer) maxLayer = layer;
    }

    const layers = Array.from({ length: maxLayer + 1 }, () => []);
    for (const node of nodes) layers[layerOf.get(node.id)].push(node.id);
    for (const layer of layers) layer.sort(compareNames);

    const positionInLayer = () => {
      const pos = new Map();
      for (const layer of layers) layer.forEach((id, idx) => pos.set(id, idx));
      return pos;
    };

    for (let sweep = 0; sweep < 6; sweep++) {
      const pos = positionInLayer();
      if (sweep % 2 === 0) {
        for (let l = 1; l < layers.length; l++) {
          layers[l].sort((a, b) => {
            const parentsA = dagIn.get(a);
            const parentsB = dagIn.get(b);
            const avgA = parentsA.length === 0 ? pos.get(a) : parentsA.reduce((s, p) => s + pos.get(p), 0) / parentsA.length;
            const avgB = parentsB.length === 0 ? pos.get(b) : parentsB.reduce((s, p) => s + pos.get(p), 0) / parentsB.length;
            return avgA !== avgB ? avgA - avgB : compareNames(a, b);
          });
        }
      } else {
        for (let l = layers.length - 2; l >= 0; l--) {
          layers[l].sort((a, b) => {
            const childrenA = dagOut.get(a);
            const childrenB = dagOut.get(b);
            const avgA = childrenA.length === 0 ? pos.get(a) : childrenA.reduce((s, c) => s + pos.get(c), 0) / childrenA.length;
            const avgB = childrenB.length === 0 ? pos.get(b) : childrenB.reduce((s, c) => s + pos.get(c), 0) / childrenB.length;
            return avgA !== avgB ? avgA - avgB : compareNames(a, b);
          });
        }
      }
    }

    const nodeSep = 28;
    const rankSep = 74;
    const padX = 28;
    const padY = 28;
    const sized = new Map();
    for (const node of nodes) {
      const dim = measureNode(node);
      sized.set(node.id, { ...node, width: dim.width, height: dim.height, x: 0, y: 0, layer: layerOf.get(node.id) });
    }

    const layerWidths = layers.map((layer) =>
      layer.length === 0
        ? 0
        : layer.reduce((sum, id) => sum + sized.get(id).width, 0) + nodeSep * (layer.length - 1),
    );
    const maxWidth = Math.max(320, ...layerWidths);

    let currentY = padY;
    for (let l = 0; l < layers.length; l++) {
      const layer = layers[l];
      const rowHeight = layer.length === 0 ? 0 : Math.max(...layer.map((id) => sized.get(id).height));
      let currentX = padX + (maxWidth - layerWidths[l]) / 2;
      for (const id of layer) {
        const box = sized.get(id);
        box.x = currentX;
        box.y = currentY + (rowHeight - box.height) / 2;
        currentX += box.width + nodeSep;
      }
      currentY += rowHeight + rankSep;
    }

    const routedEdges = validEdges.map((edge) => {
      const from = sized.get(edge.source);
      const to = sized.get(edge.target);
      const sx = from.x + from.width / 2;
      const tx = to.x + to.width / 2;
      let d;
      let labelX;
      let labelY;
      if (from.layer < to.layer) {
        const sy = from.y + from.height;
        const ty = to.y;
        const midY = (sy + ty) / 2;
        d = `M ${sx} ${sy} C ${sx} ${midY}, ${tx} ${midY}, ${tx} ${ty}`;
        labelX = (sx + tx) / 2 + 6;
        labelY = midY;
      } else if (from.layer === to.layer) {
        const sy = from.y;
        const ty = to.y;
        const arcY = Math.min(sy, ty) - 34;
        d = `M ${sx} ${sy} C ${sx} ${arcY}, ${tx} ${arcY}, ${tx} ${ty}`;
        labelX = (sx + tx) / 2;
        labelY = arcY - 4;
      } else {
        const sy = from.y;
        const ty = to.y + to.height;
        const sideOffset = (sx <= tx ? -1 : 1) * 44;
        const midY = (sy + ty) / 2;
        d = `M ${sx} ${sy} C ${sx + sideOffset} ${midY}, ${tx + sideOffset} ${midY}, ${tx} ${ty}`;
        labelX = (sx + tx) / 2 + sideOffset * 0.7;
        labelY = midY;
      }
      return { ...edge, d, labelX, labelY };
    });

    return {
      nodes: [...sized.values()],
      nodeMap: sized,
      edges: routedEdges,
      width: maxWidth + padX * 2,
      height: Math.max(200, currentY - rankSep + padY),
    };
  };

  const renderFallbackSvg = (nodes, edges) => {
    const layout = computeFallbackLayout(nodes, edges);
    const svg = document.createElementNS(SVG_NS, "svg");
    const bounds = { x: 0, y: 0, width: layout.width, height: layout.height };
    svg.setAttribute("viewBox", `${bounds.x} ${bounds.y} ${bounds.width} ${bounds.height}`);

    const defs = document.createElementNS(SVG_NS, "defs");
    const makeMarker = (id, colorVar) => {
      const marker = document.createElementNS(SVG_NS, "marker");
      marker.setAttribute("id", id);
      marker.setAttribute("viewBox", "0 0 10 10");
      marker.setAttribute("refX", "9");
      marker.setAttribute("refY", "5");
      marker.setAttribute("markerWidth", "4.5");
      marker.setAttribute("markerHeight", "4.5");
      marker.setAttribute("orient", "auto-start-reverse");
      const arrow = document.createElementNS(SVG_NS, "path");
      arrow.setAttribute("d", "M 0 1.5 L 10 5 L 0 8.5 z");
      arrow.setAttribute("fill", `var(${colorVar})`);
      marker.appendChild(arrow);
      return marker;
    };
    defs.appendChild(makeMarker("arrow-default", "--edge"));
    defs.appendChild(makeMarker("arrow-dependency", "--dependency"));
    defs.appendChild(makeMarker("arrow-dependent", "--dependent"));
    svg.appendChild(defs);

    const edgeLayer = document.createElementNS(SVG_NS, "g");
    const nodeLayer = document.createElementNS(SVG_NS, "g");
    svg.appendChild(edgeLayer);
    svg.appendChild(nodeLayer);

    const edgeElements = [];
    for (const edge of layout.edges) {
      const g = document.createElementNS(SVG_NS, "g");
      g.setAttribute("class", "edge");
      const path = document.createElementNS(SVG_NS, "path");
      path.setAttribute("d", edge.d);
      path.setAttribute("stroke-width", String(edge.strokeWidth ?? 0.8));
      path.setAttribute("marker-end", "url(#arrow-default)");
      g.appendChild(path);
      if (edge.label && edge.labelX !== null && edge.labelY !== null) {
        const text = document.createElementNS(SVG_NS, "text");
        text.setAttribute("x", String(edge.labelX));
        text.setAttribute("y", String(edge.labelY));
        text.setAttribute("text-anchor", "middle");
        text.textContent = edge.label;
        g.appendChild(text);
      }
      edgeLayer.appendChild(g);
      edgeElements.push({ element: g, path, source: edge.source, target: edge.target, usesMarkers: true });
    }

    const nodeElements = new Map();
    for (const node of layout.nodes) {
      const g = document.createElementNS(SVG_NS, "g");
      const classes = ["node", node.colorClass];
      if (node.external) classes.push("external");
      g.setAttribute("class", classes.join(" "));
      const rect = document.createElementNS(SVG_NS, "rect");
      rect.setAttribute("x", String(node.x));
      rect.setAttribute("y", String(node.y));
      rect.setAttribute("width", String(node.width));
      rect.setAttribute("height", String(node.height));
      rect.setAttribute("rx", "4");
      rect.setAttribute("ry", "4");
      g.appendChild(rect);
      const label = document.createElementNS(SVG_NS, "text");
      label.setAttribute("class", "label");
      label.setAttribute("x", String(node.x + node.width / 2));
      label.setAttribute("y", String(node.sublabel ? node.y + 13 : node.y + node.height / 2 + 3.5));
      label.setAttribute("text-anchor", "middle");
      label.textContent = node.label;
      g.appendChild(label);
      if (node.sublabel) {
        const sub = document.createElementNS(SVG_NS, "text");
        sub.setAttribute("class", "sublabel");
        sub.setAttribute("x", String(node.x + node.width / 2));
        sub.setAttribute("y", String(node.y + 25));
        sub.setAttribute("text-anchor", "middle");
        sub.textContent = node.sublabel;
        g.appendChild(sub);
      }
      const title = document.createElementNS(SVG_NS, "title");
      title.textContent = node.tooltip ?? node.label;
      g.appendChild(title);
      nodeLayer.appendChild(g);
      nodeElements.set(node.id, g);
    }

    return { svg, bounds, nodeElements, edgeElements, edgeContainer: edgeLayer };
  };

  const renderVizSvg = async (nodes, edges, isPackageGraph) => {
    const viz = await vizPromise;
    const fontPx = isPackageGraph ? 11 : 10;
    const edgeFontPx = isPackageGraph ? 9 : 8.5;
    const { idToDot, dotToNode, validEdges, nodeLines, formatEdge } = buildDotParts(
      nodes,
      edges,
      isPackageGraph,
      fontPx,
    );

    let svg;
    const useTwoPass = !isPackageGraph && validEdges.length > nodes.length * 1.5;
    if (useTwoPass) {
      const reduced = reduceEdgesForLayout(nodes, validEdges);
      const layoutDot = [
        "digraph {",
        "  graph [nodesep=0.12, ranksep=0.45];",
        `  node [shape=box, style=rounded, fontname="Courier", fontsize=${fontPx}, fixedsize=true];`,
        ...nodeLines,
        ...reduced.map((edge) => `  "${idToDot.get(edge.source)}" -> "${idToDot.get(edge.target)}";`),
        "}",
      ].join("\n");
      const layoutJson = JSON.parse(viz.renderString(layoutDot, { format: "json", engine: "dot" }));
      const posLines = (layoutJson.objects ?? []).map((obj) => {
        const [x, y] = obj.pos.split(",").map((val) => (parseFloat(val) / 72).toFixed(3));
        return `  "${obj.name}" [pos="${x},${y}!", width=${obj.width}, height=${obj.height}];`;
      });
      const drawDot = [
        "digraph {",
        "  graph [bgcolor=transparent, splines=true];",
        `  node [shape=box, style=rounded, fontname="Courier", fontsize=${fontPx}, fixedsize=true];`,
        `  edge [arrowsize=0.45, penwidth=0.75, fontname="Courier", fontsize=${edgeFontPx}];`,
        ...nodeLines,
        ...posLines,
        ...validEdges.map(formatEdge),
        "}",
      ].join("\n");
      svg = viz.renderSVGElement(drawDot, { engine: "neato" });
    } else {
      const graphAttrs = isPackageGraph
        ? "bgcolor=transparent, nodesep=0.24, ranksep=0.48, splines=true"
        : "bgcolor=transparent, nodesep=0.12, ranksep=0.42, splines=true";
      const singleDot = [
        "digraph {",
        `  graph [${graphAttrs}];`,
        `  node [shape=box, style=rounded, fontname="Courier", fontsize=${fontPx}, fixedsize=true];`,
        `  edge [arrowsize=0.5, penwidth=0.8, fontname="Courier", fontsize=${edgeFontPx}];`,
        ...nodeLines,
        ...validEdges.map(formatEdge),
        "}",
      ].join("\n");
      svg = viz.renderSVGElement(singleDot, { engine: "dot" });
    }

    const viewBox = svg.viewBox.baseVal;
    const bounds = { x: viewBox.x, y: viewBox.y, width: viewBox.width, height: viewBox.height };
    svg.removeAttribute("width");
    svg.removeAttribute("height");
    svg.style.setProperty("--node-font-size", `${fontPx}px`);

    const graphGroup = svg.querySelector("g.graph") ?? svg;
    const nodeElements = new Map();
    for (const nodeEl of svg.querySelectorAll("g.node")) {
      const titleEl = nodeEl.querySelector("title");
      const dotId = titleEl ? titleEl.textContent.trim() : "";
      const node = dotToNode.get(dotId);
      if (!node) continue;
      if (titleEl) titleEl.textContent = node.tooltip ?? node.id;
      nodeEl.classList.add(node.colorClass);
      if (node.external) nodeEl.classList.add("external");
      nodeElements.set(node.id, nodeEl);
    }

    const edgeElements = [];
    for (const edgeEl of svg.querySelectorAll("g.edge")) {
      const titleEl = edgeEl.querySelector("title");
      if (!titleEl) continue;
      const parts = titleEl.textContent.split("->");
      if (parts.length !== 2) continue;
      const sourceNode = dotToNode.get(parts[0].trim());
      const targetNode = dotToNode.get(parts[1].trim());
      if (!sourceNode || !targetNode) continue;
      titleEl.textContent = `${sourceNode.id} -> ${targetNode.id}`;
      edgeElements.push({
        element: edgeEl,
        path: edgeEl.querySelector("path"),
        source: sourceNode.id,
        target: targetNode.id,
        usesMarkers: false,
      });
    }

    return { svg, bounds, nodeElements, edgeElements, edgeContainer: graphGroup };
  };

  const renderGraphView = async (config) => {
    const generation = ++renderGeneration;
    document.body.classList.remove("doc-mode");
    app.innerHTML = `
      <main class="graph-layout">
        <div id="canvas"></div>
        <aside id="panel" aria-live="polite"></aside>
        <div class="zoom">
          <button type="button" id="zoom-in" aria-label="Zoom in">+</button>
          <button type="button" id="zoom-out" aria-label="Zoom out">-</button>
          <button type="button" id="fit">Fit</button>
        </div>
      </main>`;

    const canvas = document.getElementById("canvas");
    const panel = document.getElementById("panel");
    const nodeById = new Map(config.nodes.map((node) => [node.id, node]));

    let rendered;
    if (vizPromise) {
      try {
        rendered = await renderVizSvg(config.nodes, config.edges, Boolean(config.isPackageGraph));
      } catch (_error) {
        rendered = renderFallbackSvg(config.nodes, config.edges);
      }
    } else {
      rendered = renderFallbackSvg(config.nodes, config.edges);
    }
    if (generation !== renderGeneration) return;

    const { svg, bounds, nodeElements, edgeElements, edgeContainer } = rendered;

    const dependencies = new Map(config.nodes.map((node) => [node.id, []]));
    const dependents = new Map(config.nodes.map((node) => [node.id, []]));
    for (const entry of edgeElements) {
      dependencies.get(entry.source)?.push(entry.target);
      dependents.get(entry.target)?.push(entry.source);
    }

    let shown = null;

    const clearHighlight = () => {
      svg.classList.remove("focused");
      for (const el of nodeElements.values()) {
        el.classList.remove("focus", "dependency", "dependent", "member");
      }
      for (const entry of edgeElements) {
        entry.element.classList.remove("dependency", "dependent", "member");
        if (entry.usesMarkers && entry.path) entry.path.setAttribute("marker-end", "url(#arrow-default)");
      }
    };

    const highlightGroup = (groupKey) => {
      clearHighlight();
      svg.classList.add("focused");
      for (const node of config.nodes) {
        if (node.group === groupKey) nodeElements.get(node.id)?.classList.add("member");
      }
      for (const entry of edgeElements) {
        if (nodeById.get(entry.source)?.group === groupKey && nodeById.get(entry.target)?.group === groupKey) {
          entry.element.classList.add("member");
          edgeContainer.appendChild(entry.element);
        }
      }
    };

    const bindOverviewEvents = () => {
      for (const row of panel.querySelectorAll("[data-group]")) {
        row.addEventListener("mouseenter", () => highlightGroup(row.dataset.group));
        row.addEventListener("mouseleave", clearHighlight);
      }
    };

    const showNode = (id) => {
      shown = id;
      clearHighlight();
      if (id === null) {
        panel.innerHTML = config.renderOverview(dependencies, dependents);
        bindOverviewEvents();
        return;
      }
      svg.classList.add("focused");
      nodeElements.get(id)?.classList.add("focus");
      for (const dep of dependencies.get(id) ?? []) nodeElements.get(dep)?.classList.add("dependency");
      for (const dep of dependents.get(id) ?? []) nodeElements.get(dep)?.classList.add("dependent");
      for (const entry of edgeElements) {
        if (entry.source === id) {
          entry.element.classList.add("dependency");
          if (entry.usesMarkers && entry.path) entry.path.setAttribute("marker-end", "url(#arrow-dependency)");
          edgeContainer.appendChild(entry.element);
        } else if (entry.target === id) {
          entry.element.classList.add("dependent");
          if (entry.usesMarkers && entry.path) entry.path.setAttribute("marker-end", "url(#arrow-dependent)");
          edgeContainer.appendChild(entry.element);
        }
      }
      panel.innerHTML = config.renderDetails(id, dependencies, dependents);
    };

    for (const [id, nodeEl] of nodeElements) {
      const node = nodeById.get(id);
      nodeEl.addEventListener("mouseenter", () => {
        if (id !== shown && !canvas.classList.contains("panning")) showNode(id);
      });
      nodeEl.addEventListener("click", (event) => {
        if (dragged) return;
        event.stopPropagation();
        if (node?.href) location.hash = node.href;
      });
    }

    canvas.appendChild(svg);

    let view = { ...bounds };
    const applyView = () => {
      svg.setAttribute("viewBox", `${view.x} ${view.y} ${view.width} ${view.height}`);
    };

    const fit = () => {
      const rect = canvas.getBoundingClientRect();
      if (rect.width === 0 || rect.height === 0) {
        view = { ...bounds };
        applyView();
        return;
      }
      const rawScale = Math.min(rect.width / bounds.width, rect.height / bounds.height) * 0.94;
      const scale = Math.min(1.25, rawScale);
      const fittedWidth = rect.width / scale;
      const fittedHeight = rect.height / scale;
      view = {
        x: bounds.x + (bounds.width - fittedWidth) / 2,
        y: bounds.y + (bounds.height - fittedHeight) / 2,
        width: fittedWidth,
        height: fittedHeight,
      };
      applyView();
    };

    const zoomBy = (factor, clientX, clientY) => {
      const rect = canvas.getBoundingClientRect();
      const px = rect.width > 0 ? (clientX - rect.left) / rect.width : 0.5;
      const py = rect.height > 0 ? (clientY - rect.top) / rect.height : 0.5;
      const nextWidth = Math.max(bounds.width * 0.12, Math.min(bounds.width * 4, view.width * factor));
      const nextHeight = (nextWidth / view.width) * view.height;
      view = {
        x: view.x + (view.width - nextWidth) * px,
        y: view.y + (view.height - nextHeight) * py,
        width: nextWidth,
        height: nextHeight,
      };
      applyView();
    };

    let dragStart = null;
    let dragged = false;
    canvas.addEventListener("pointerdown", (event) => {
      if (event.button !== 0) return;
      dragStart = { x: event.clientX, y: event.clientY, viewX: view.x, viewY: view.y };
      dragged = false;
    });
    window.addEventListener("pointermove", (event) => {
      if (!dragStart) return;
      const dx = event.clientX - dragStart.x;
      const dy = event.clientY - dragStart.y;
      if (!dragged && Math.hypot(dx, dy) > 4) {
        dragged = true;
        canvas.classList.add("panning");
      }
      if (dragged) {
        const rect = canvas.getBoundingClientRect();
        view.x = dragStart.viewX - (dx / rect.width) * view.width;
        view.y = dragStart.viewY - (dy / rect.height) * view.height;
        applyView();
      }
    });
    window.addEventListener("pointerup", () => {
      dragStart = null;
      canvas.classList.remove("panning");
      setTimeout(() => {
        dragged = false;
      }, 0);
    });
    canvas.addEventListener("click", () => {
      if (!dragged) showNode(null);
    });
    canvas.addEventListener(
      "wheel",
      (event) => {
        event.preventDefault();
        const factor = event.deltaY > 0 ? 1.15 : 0.87;
        zoomBy(factor, event.clientX, event.clientY);
      },
      { passive: false },
    );

    document.getElementById("zoom-in").addEventListener("click", () => {
      const rect = canvas.getBoundingClientRect();
      zoomBy(0.78, rect.left + rect.width / 2, rect.top + rect.height / 2);
    });
    document.getElementById("zoom-out").addEventListener("click", () => {
      const rect = canvas.getBoundingClientRect();
      zoomBy(1.28, rect.left + rect.width / 2, rect.top + rect.height / 2);
    });
    document.getElementById("fit").addEventListener("click", fit);

    showNode(null);
    requestAnimationFrame(fit);
  };

  const renderPackageChip = (pkgName) => {
    const label = `<span class="dot ${packageColorClass(pkgName)}"></span>${escapeHtml(pkgName)}`;
    if (packageMap.has(pkgName)) {
      return `<a class="chip" href="#/package/${encodeURIComponent(pkgName)}">${label}</a>`;
    }
    return `<span class="chip external">${label}</span>`;
  };

  const renderModuleChip = (modPath, externalFlag = false) => {
    const pkgName = modulePackageName(modPath);
    const label = `<span class="dot ${packageColorClass(pkgName)}"></span>${escapeHtml(modPath)}`;
    const extraClass = externalFlag ? " external" : "";
    if (moduleMap.has(modPath)) {
      return `<a class="chip${extraClass}" href="#/module/${encodeURIComponent(modPath)}">${label}</a>`;
    }
    return `<span class="chip external">${label}</span>`;
  };

  const renderChipList = (items, renderer) =>
    items.length === 0
      ? '<p class="muted">None</p>'
      : `<div class="chips">${[...items].sort(compareNames).map(renderer).join("")}</div>`;

  const renderPackagesGraph = () => {
    stdToggleWrap.hidden = true;
    breadcrumbs.innerHTML = `
      <span class="current">${escapeHtml(data.name)}</span>
      <a class="nav-tab active" href="#/">Packages</a>
      <a class="nav-tab" href="#/modules">All Modules</a>`;

    const nodes = data.packages.map((pkg) => {
      const count = pkg.modules.length;
      return {
        id: pkg.name,
        label: pkg.name,
        sublabel: `${count} ${count === 1 ? "module" : "modules"}`,
        colorClass: packageColorClass(pkg.name),
        group: pkg.name,
        href: `#/package/${encodeURIComponent(pkg.name)}`,
        tooltip: `${pkg.name} (${pkg.directory})`,
      };
    });

    const edges = data.package_edges.map((edge) => ({
      source: edge.source,
      target: edge.target,
      label: edge.module_links > 0 ? String(edge.module_links) : "",
      strokeWidth: Math.min(4, 1 + Math.log1p(edge.module_links) * 0.7),
    }));

    renderGraphView({
      nodes,
      edges,
      isPackageGraph: true,
      renderOverview: () => `
        <h2>${data.packages.length} ${data.packages.length === 1 ? "package" : "packages"}</h2>
        <p class="muted">${data.modules.length} ${data.modules.length === 1 ? "module" : "modules"} across the project</p>
        <p>An arrow points from a package to a package it depends on. Click a package to inspect its modules and external connections.</p>
        <p>Hover a package to highlight its direct <b class="dependency-key">dependencies</b> and <b class="dependent-key">dependents</b>. Drag to pan and scroll to zoom.</p>
        <h3>Packages</h3>
        <div class="legend">${[...data.packages]
          .sort((a, b) => compareNames(a.name, b.name))
          .map(
            (pkg) =>
              `<a class="legend-row" href="#/package/${encodeURIComponent(pkg.name)}">` +
              `<span class="dot ${packageColorClass(pkg.name)}"></span>` +
              `${escapeHtml(pkg.name)}<span class="count">${pkg.modules.length}</span></a>`,
          )
          .join("")}</div>`,
      renderDetails: (pkgName, dependencies, dependents) => {
        const pkg = packageMap.get(pkgName);
        const directDeps = dependencies.get(pkgName) ?? [];
        const directDependents = dependents.get(pkgName) ?? [];
        const allDeps = findReachable(pkgName, dependencies);
        const allDependents = findReachable(pkgName, dependents);
        const grantsHtml =
          pkg.dependencies.length === 0
            ? '<p class="muted">None</p>'
            : `<div class="grant-list">${pkg.dependencies
                .map(
                  (dep) =>
                    `<div class="grant-row">${renderPackageChip(dep.package_name)}` +
                    `${
                      dep.capabilities.length === 0
                        ? '<span class="badge">pure</span>'
                        : dep.capabilities.map((cap) => `<span class="badge">${escapeHtml(cap)}</span>`).join("")
                    }</div>`,
                )
                .join("")}</div>`;
        return `
          <h2><a href="#/package/${encodeURIComponent(pkg.name)}">${escapeHtml(pkg.name)}</a></h2>
          <p class="muted">${escapeHtml(pkg.directory)}${pkg.truss_version ? ` · truss ${escapeHtml(pkg.truss_version)}` : ""}</p>
          <h3>Modules · ${pkg.modules.length}</h3>
          ${renderChipList(pkg.modules, (m) => renderModuleChip(m))}
          <h3><span class="dependency-key">Depends on</span> · ${directDeps.length} directly, ${allDeps.size} in total</h3>
          ${grantsHtml}
          <h3><span class="dependent-key">Used by</span> · ${directDependents.length} directly, ${allDependents.size} in total</h3>
          ${renderChipList(directDependents, renderPackageChip)}`;
      },
    });
  };

  const renderPackageModulesGraph = (pkgName) => {
    const pkg = packageMap.get(pkgName);
    if (!pkg) {
      renderPackagesGraph();
      return;
    }
    const showStd = stdToggle.checked;
    stdToggleWrap.hidden = false;
    breadcrumbs.innerHTML = `
      <a class="nav-tab" href="#/">Packages</a>
      <span class="sep">/</span>
      <span class="current"><span class="dot ${packageColorClass(pkg.name)}" style="display:inline-block;margin-right:6px;"></span>${escapeHtml(pkg.name)}</span>
      <a class="nav-tab" href="#/modules">All Modules</a>`;

    const internalSet = new Set(pkg.modules);
    const nodeIds = new Set(pkg.modules);
    const edgeSet = new Set();
    const edges = [];

    const addEdge = (source, target) => {
      if (source === target) return;
      const key = `${source}->${target}`;
      if (edgeSet.has(key)) return;
      edgeSet.add(key);
      const weight = moduleEdgeWeight(source, target);
      edges.push({
        source,
        target,
        label: weight > 0 ? String(weight) : "",
        strokeWidth: Math.min(2.2, 0.8 + Math.log1p(weight) * 0.28),
      });
    };

    for (const modPath of pkg.modules) {
      const mod = moduleMap.get(modPath);
      if (!mod) continue;
      for (const target of moduleConnections(mod)) {
        const isProjectMod = moduleMap.has(target);
        const isStd = target.startsWith("standard.") || target === "standard";
        if (isProjectMod || (showStd && isStd)) {
          nodeIds.add(target);
          addEdge(modPath, target);
        }
      }
      for (const caller of moduleDependentsMap.get(modPath) ?? []) {
        if (moduleMap.has(caller)) {
          nodeIds.add(caller);
          addEdge(caller, modPath);
        }
      }
    }

    const nodes = [...nodeIds].sort(compareNames).map((id) => {
      const isInternal = internalSet.has(id);
      const ownerPkg = modulePackageName(id);
      return {
        id,
        label: moduleShortLabel(id, ownerPkg),
        colorClass: packageColorClass(ownerPkg),
        group: ownerPkg,
        external: !isInternal,
        href: moduleMap.has(id) ? `#/module/${encodeURIComponent(id)}` : null,
        tooltip: isInternal ? `${id} (click for module docs)` : `${id} (from package ${ownerPkg})`,
      };
    });

    const externalOutgoing = new Set();
    const externalIncoming = new Set();
    for (const edge of edges) {
      if (internalSet.has(edge.source) && !internalSet.has(edge.target)) externalOutgoing.add(edge.target);
      if (!internalSet.has(edge.source) && internalSet.has(edge.target)) externalIncoming.add(edge.source);
    }

    renderGraphView({
      nodes,
      edges,
      renderOverview: () => `
        <h2>${escapeHtml(pkg.name)}</h2>
        <p class="muted">${escapeHtml(pkg.directory)} · ${pkg.modules.length} ${pkg.modules.length === 1 ? "module" : "modules"}</p>
        <p>Solid nodes belong to <b>${escapeHtml(pkg.name)}</b>. Dashed nodes are modules in other packages connected by outgoing or incoming edges. Click any module to open its documentation.</p>
        <h3>Modules in ${escapeHtml(pkg.name)}</h3>
        ${renderChipList(pkg.modules, (m) => renderModuleChip(m))}
        <h3><span class="dependency-key">Outgoing project edges</span> · ${externalOutgoing.size}</h3>
        ${renderChipList([...externalOutgoing], (m) => renderModuleChip(m, true))}
        <h3><span class="dependent-key">Incoming project edges</span> · ${externalIncoming.size}</h3>
        ${renderChipList([...externalIncoming], (m) => renderModuleChip(m, true))}`,
      renderDetails: (modPath, dependencies, dependents) => {
        const mod = moduleMap.get(modPath);
        const directDeps = dependencies.get(modPath) ?? [];
        const directDependents = dependents.get(modPath) ?? [];
        const ownerPkg = modulePackageName(modPath);
        const title = mod
          ? `<a href="#/module/${encodeURIComponent(modPath)}">${escapeHtml(modPath)}</a>`
          : escapeHtml(modPath);
        return `
          <h2>${title}</h2>
          <p class="muted">package ${renderPackageChip(ownerPkg)}</p>
          ${mod ? `<p class="muted">${mod.files.length} ${mod.files.length === 1 ? "file" : "files"} · ${mod.line_count} ${mod.line_count === 1 ? "line" : "lines"} · ${mod.interface_items.length} public items</p>` : ""}
          <h3><span class="dependency-key">Depends on</span> · ${directDeps.length}</h3>
          ${renderChipList(directDeps, (m) => renderModuleChip(m, !internalSet.has(m)))}
          <h3><span class="dependent-key">Used by</span> · ${directDependents.length}</h3>
          ${renderChipList(directDependents, (m) => renderModuleChip(m, !internalSet.has(m)))}`;
      },
    });
  };

  const renderAllModulesGraph = () => {
    const showStd = stdToggle.checked;
    stdToggleWrap.hidden = false;
    breadcrumbs.innerHTML = `
      <span class="current">${escapeHtml(data.name)}</span>
      <a class="nav-tab" href="#/">Packages</a>
      <a class="nav-tab active" href="#/modules">All Modules</a>`;

    const nodeIds = new Set(data.modules.map((mod) => mod.path));
    const edgeSet = new Set();
    const edges = [];

    for (const mod of data.modules) {
      for (const target of moduleConnections(mod)) {
        const isProjectMod = moduleMap.has(target);
        const isStd = target.startsWith("standard.") || target === "standard";
        if (isProjectMod || (showStd && isStd)) {
          nodeIds.add(target);
          const key = `${mod.path}->${target}`;
          if (!edgeSet.has(key)) {
            edgeSet.add(key);
            const weight = moduleEdgeWeight(mod.path, target);
            edges.push({
              source: mod.path,
              target,
              label: weight > 0 ? String(weight) : "",
              strokeWidth: Math.min(2.2, 0.8 + Math.log1p(weight) * 0.28),
            });
          }
        }
      }
    }

    const nodes = [...nodeIds].sort(compareNames).map((id) => {
      const ownerPkg = modulePackageName(id);
      const isProjectMod = moduleMap.has(id);
      return {
        id,
        label: moduleShortLabel(id, ownerPkg),
        colorClass: packageColorClass(ownerPkg),
        group: ownerPkg,
        external: !isProjectMod,
        href: isProjectMod ? `#/module/${encodeURIComponent(id)}` : null,
        tooltip: id,
      };
    });

    renderGraphView({
      nodes,
      edges,
      renderOverview: () => `
        <h2>${data.modules.length} ${data.modules.length === 1 ? "module" : "modules"}</h2>
        <p>Every module in the project, colored by package. Hover a package below to highlight its modules. Click a module to read its documentation.</p>
        <h3>Packages</h3>
        <div class="legend">${[...data.packages]
          .sort((a, b) => compareNames(a.name, b.name))
          .map(
            (pkg) =>
              `<a class="legend-row" data-group="${escapeHtml(pkg.name)}" href="#/package/${encodeURIComponent(pkg.name)}">` +
              `<span class="dot ${packageColorClass(pkg.name)}"></span>` +
              `${escapeHtml(pkg.name)}<span class="count">${pkg.modules.length}</span></a>`,
          )
          .join("")}</div>`,
      renderDetails: (modPath, dependencies, dependents) => {
        const mod = moduleMap.get(modPath);
        const directDeps = dependencies.get(modPath) ?? [];
        const directDependents = dependents.get(modPath) ?? [];
        const allDeps = findReachable(modPath, dependencies);
        const allDependents = findReachable(modPath, dependents);
        const ownerPkg = modulePackageName(modPath);
        const title = mod
          ? `<a href="#/module/${encodeURIComponent(modPath)}">${escapeHtml(modPath)}</a>`
          : escapeHtml(modPath);
        return `
          <h2>${title}</h2>
          <p class="muted">package ${renderPackageChip(ownerPkg)}</p>
          <h3><span class="dependency-key">Depends on</span> · ${directDeps.length} directly, ${allDeps.size} in total</h3>
          ${renderChipList(directDeps, (m) => renderModuleChip(m, !moduleMap.has(m)))}
          <h3><span class="dependent-key">Used by</span> · ${directDependents.length} directly, ${allDependents.size} in total</h3>
          ${renderChipList(directDependents, (m) => renderModuleChip(m, !moduleMap.has(m)))}`;
      },
    });
  };

  const TRUSS_KEYWORDS = new Set([
    "public", "internal", "opaque", "tuple", "type", "fn", "trait", "capability",
    "impl", "for", "const", "theorem", "law", "derives", "invariant", "uses",
    "requires", "ensures", "decreases", "modifies", "cost", "time", "allocations",
    "allocated_bytes", "amortized", "lends", "mut", "own", "view", "self",
    "indirect", "generic", "unless", "where", "if", "else", "match", "forall", "exists",
  ]);

  const PRELUDE_CAPABILITIES = new Set([
    "Console", "FileRead", "FileWrite", "NetworkClient", "NetworkServer", "Handles",
    "Clock", "Random", "Environment", "Log", "Processes", "Signals", "Tasks",
    "Terminal", "Panic", "RunForever",
  ]);

  const PRELUDE_TRAITS = new Set([
    "Equal", "Ordered", "Hash", "Copyable", "Display", "Default", "From", "TryFrom",
    "Plain", "Storable", "Index", "IndexMut", "IndexAssign", "Iterable", "IterableMut",
    "Cursor", "FiniteCursor", "IntoCursor", "FromTemplate", "FromElements", "FromEntries",
    "Model", "SignedInteger", "UnsignedInteger", "FixedWidthInteger",
  ]);

  const buildImportAliasMap = (mod) => {
    const aliases = new Map();
    for (const importPath of mod.imports) {
      const dot = importPath.lastIndexOf(".");
      const last = dot >= 0 ? importPath.slice(dot + 1) : importPath;
      aliases.set(last, importPath);
    }
    return aliases;
  };

  const renderSymbolLink = (targetModPath, symName, targetItem) => {
    const slug = targetItem ? kindSlug(targetItem.kind) : "type";
    const tokClass = `tok-${slug}`;
    if (targetItem) {
      const href = `#/module/${encodeURIComponent(targetModPath)}?item=${encodeURIComponent(symName)}`;
      const title = `${targetModPath}.${symName} (${targetItem.kind})`;
      return `<a class="sig-link ${tokClass}" href="${href}" title="${escapeHtml(title)}">${escapeHtml(symName)}</a>`;
    }
    return `<span class="${tokClass}">${escapeHtml(symName)}</span>`;
  };

  const highlightSignature = (source, currentMod) => {
    const aliasMap = buildImportAliasMap(currentMod);
    const localSymbols = symbolIndex.get(currentMod.path);
    const tokenPattern =
      /"(?:\\.|[^"\\])*"|\b(?:[a-z_][a-z0-9_]*\.)+[A-Z][A-Za-z0-9_]*\b|\b[A-Z][A-Za-z0-9_]*\b|\b[a-z_][a-z0-9_]*\b/g;
    let out = "";
    let lastIndex = 0;
    let expectDeclKind = null;
    for (const match of source.matchAll(tokenPattern)) {
      const idx = match.index;
      if (idx > lastIndex) out += escapeHtml(source.slice(lastIndex, idx));
      const word = match[0];
      if (word.startsWith('"')) {
        out += `<span class="tok-str">${escapeHtml(word)}</span>`;
        expectDeclKind = null;
      } else if (word.includes(".")) {
        const lastDot = word.lastIndexOf(".");
        const prefix = word.slice(0, lastDot);
        const symName = word.slice(lastDot + 1);
        const targetModPath = moduleMap.has(prefix) ? prefix : aliasMap.get(prefix) ?? null;
        const targetItem = targetModPath ? symbolIndex.get(targetModPath)?.get(symName) ?? null : null;
        out += `<span class="tok-mod">${escapeHtml(prefix)}.</span>`;
        out += renderSymbolLink(targetModPath ?? prefix, symName, targetItem);
        expectDeclKind = null;
      } else if (word[0] >= "A" && word[0] <= "Z") {
        const localItem = localSymbols?.get(word) ?? null;
        if (localItem) {
          out += renderSymbolLink(currentMod.path, word, localItem);
        } else if (PRELUDE_CAPABILITIES.has(word)) {
          out += `<span class="tok-capability">${escapeHtml(word)}</span>`;
        } else if (PRELUDE_TRAITS.has(word)) {
          out += `<span class="tok-trait">${escapeHtml(word)}</span>`;
        } else {
          out += `<span class="tok-type">${escapeHtml(word)}</span>`;
        }
        expectDeclKind = null;
      } else if (TRUSS_KEYWORDS.has(word)) {
        out += `<span class="tok-kw">${escapeHtml(word)}</span>`;
        if (word === "fn") expectDeclKind = "fn";
        else if (word === "const") expectDeclKind = "const";
        else if (word === "theorem") expectDeclKind = "theorem";
        else expectDeclKind = null;
      } else if (expectDeclKind) {
        out += `<span class="tok-${expectDeclKind}">${escapeHtml(word)}</span>`;
        expectDeclKind = null;
      } else {
        out += escapeHtml(word);
      }
      lastIndex = idx + word.length;
    }
    if (lastIndex < source.length) out += escapeHtml(source.slice(lastIndex));
    return out;
  };

  const renderUsesTable = (usesList, targetModOverride = null) => {
    if (usesList.length === 0) return '<p class="muted">None</p>';
    return `<div class="use-list">${usesList
      .map(
        (entry) => {
          const defMod = targetModOverride ?? entry.module_path;
          const symsHtml = entry.symbols
            .map((sym) => {
              const targetItem = symbolIndex.get(defMod)?.get(sym) ?? null;
              return renderSymbolLink(defMod, sym, targetItem);
            })
            .join("");
          return `
            <div class="use-row">
              <div>${renderModuleChip(entry.module_path, !moduleMap.has(entry.module_path))}</div>
              <div class="use-symbols">${symsHtml}</div>
            </div>`;
        },
      )
      .join("")}</div>`;
  };

  const splitTopLevel = (text, delimiter) => {
    const parts = [];
    let paren = 0;
    let bracket = 0;
    let brace = 0;
    let inString = false;
    let start = 0;
    for (let i = 0; i < text.length; i++) {
      const ch = text[i];
      if (inString) {
        if (ch === "\\") {
          i++;
        } else if (ch === '"') {
          inString = false;
        }
        continue;
      }
      if (ch === '"') {
        inString = true;
      } else if (ch === "(") {
        paren++;
      } else if (ch === ")") {
        if (paren > 0) paren--;
      } else if (ch === "[") {
        bracket++;
      } else if (ch === "]") {
        if (bracket > 0) bracket--;
      } else if (ch === "{") {
        brace++;
      } else if (ch === "}") {
        if (brace > 0) brace--;
      } else if (ch === delimiter && paren === 0 && bracket === 0 && brace === 0) {
        parts.push(text.slice(start, i));
        start = i + 1;
      }
    }
    parts.push(text.slice(start));
    return parts;
  };

  const findMatchingClose = (text, openIndex, openCh, closeCh) => {
    let depth = 0;
    let inString = false;
    for (let i = openIndex; i < text.length; i++) {
      const ch = text[i];
      if (inString) {
        if (ch === "\\") {
          i++;
        } else if (ch === '"') {
          inString = false;
        }
        continue;
      }
      if (ch === '"') {
        inString = true;
      } else if (ch === openCh) {
        depth++;
      } else if (ch === closeCh) {
        depth--;
        if (depth === 0) return i;
      }
    }
    return -1;
  };

  const stripTypeClauses = (body) => {
    let paren = 0;
    let bracket = 0;
    let brace = 0;
    let inString = false;
    const clausePattern = /\b(?:derives|invariant|cost)\b/g;
    for (let i = 0; i < body.length; i++) {
      const ch = body[i];
      if (inString) {
        if (ch === "\\") {
          i++;
        } else if (ch === '"') {
          inString = false;
        }
        continue;
      }
      if (ch === '"') {
        inString = true;
      } else if (ch === "(") {
        paren++;
      } else if (ch === ")") {
        if (paren > 0) paren--;
      } else if (ch === "[") {
        bracket++;
      } else if (ch === "]") {
        if (bracket > 0) bracket--;
      } else if (ch === "{") {
        brace++;
      } else if (ch === "}") {
        if (brace > 0) brace--;
      } else if (paren === 0 && bracket === 0 && brace === 0) {
        const prev = i > 0 ? body[i - 1] : "\n";
        if (prev === "\n" || prev === " " || prev === "\t") {
          clausePattern.lastIndex = i;
          const match = clausePattern.exec(body);
          if (match && match.index === i) {
            return body.slice(0, i).trim();
          }
        }
      }
    }
    return body.trim();
  };

  const parseFieldList = (innerText) => {
    const fields = [];
    for (const rawPart of splitTopLevel(innerText, ",")) {
      const part = rawPart.trim();
      if (!part) continue;
      const colonParts = splitTopLevel(part, ":");
      if (colonParts.length >= 2) {
        const name = colonParts[0].trim();
        const rest = colonParts.slice(1).join(":").trim();
        const defaultSplit = splitTopLevel(rest, "=");
        const typeExpr = defaultSplit[0].trim();
        fields.push({ name, typeExpr });
      }
    }
    return fields;
  };

  const parseTypeStructure = (signature) => {
    const headMatch = signature.match(/^\s*(?:public\s+)?(?:tuple\s+)?type\s+[A-Z][A-Za-z0-9_]*/);
    if (!headMatch) return null;
    let cursor = headMatch[0].length;
    while (cursor < signature.length && /\s/.test(signature[cursor])) cursor++;
    if (signature[cursor] === "[") {
      const closeBracket = findMatchingClose(signature, cursor, "[", "]");
      if (closeBracket < 0) return null;
      cursor = closeBracket + 1;
      while (cursor < signature.length && /\s/.test(signature[cursor])) cursor++;
    }
    if (signature[cursor] === "(") {
      const closeParen = findMatchingClose(signature, cursor, "(", ")");
      if (closeParen < 0) return null;
      const fields = parseFieldList(signature.slice(cursor + 1, closeParen));
      return fields.length > 0 ? { form: "record", fields } : null;
    }
    if (signature[cursor] === "=") {
      const body = stripTypeClauses(signature.slice(cursor + 1));
      const variants = [];
      for (const rawArm of splitTopLevel(body, "|")) {
        let arm = rawArm.trim();
        if (!arm) continue;
        let isIndirect = false;
        if (arm.startsWith("indirect ") || arm.startsWith("indirect\t")) {
          isIndirect = true;
          arm = arm.slice("indirect".length).trim();
        }
        const nameMatch = arm.match(/^([A-Z][A-Za-z0-9_]*)/);
        if (!nameMatch) continue;
        const name = nameMatch[1];
        let rest = arm.slice(name.length).trim();
        let fields = [];
        if (rest.startsWith("(")) {
          const closeParen = findMatchingClose(rest, 0, "(", ")");
          if (closeParen > 0) {
            fields = parseFieldList(rest.slice(1, closeParen));
          }
        }
        variants.push({ name, isIndirect, fields });
      }
      return variants.length > 0 ? { form: "variants", variants } : null;
    }
    return null;
  };

  const typeStructureMap = new Map();
  for (const mod of data.modules) {
    for (const item of mod.interface_items) {
      if (item.kind !== "type") continue;
      const structure = parseTypeStructure(item.signature);
      if (structure) {
        typeStructureMap.set(`${mod.path}::${item.name}`, { mod, item, structure });
      }
    }
  }

  const findExpandableTypeRefs = (typeExpr, ownerMod) => {
    const aliasMap = buildImportAliasMap(ownerMod);
    const tokenPattern = /\b(?:[a-z_][a-z0-9_]*\.)+[A-Z][A-Za-z0-9_]*\b|\b[A-Z][A-Za-z0-9_]*\b/g;
    const refs = [];
    const seen = new Set();
    for (const match of typeExpr.matchAll(tokenPattern)) {
      const word = match[0];
      let targetModPath = ownerMod.path;
      let symName = word;
      if (word.includes(".")) {
        const lastDot = word.lastIndexOf(".");
        const prefix = word.slice(0, lastDot);
        symName = word.slice(lastDot + 1);
        targetModPath = moduleMap.has(prefix) ? prefix : aliasMap.get(prefix) ?? null;
      }
      if (!targetModPath) continue;
      const key = `${targetModPath}::${symName}`;
      if (seen.has(key)) continue;
      const target = typeStructureMap.get(key);
      if (target) {
        seen.add(key);
        refs.push({ key, ...target });
      }
    }
    return refs;
  };

  const hasNestedTypes = (typeEntry) => {
    if (!typeEntry) return false;
    const { mod, structure } = typeEntry;
    if (structure.form === "record") {
      return structure.fields.some((f) => findExpandableTypeRefs(f.typeExpr, mod).length > 0);
    }
    if (structure.form === "variants") {
      return structure.variants.some((v) =>
        v.fields.some((f) => findExpandableTypeRefs(f.typeExpr, mod).length > 0),
      );
    }
    return false;
  };

  const createTreeElements = (typeEntry, ancestors, expandAll) => {
    const { mod, item, structure } = typeEntry;
    const selfKey = `${mod.path}::${item.name}`;
    const nextAncestors = new Set(ancestors);
    nextAncestors.add(selfKey);
    const ul = document.createElement("ul");
    ul.className = "type-tree";

    const buildTypeRefNode = (ref, parentAncestors) => {
      const li = document.createElement("li");
      li.className = "tree-node";
      const isRecursive = parentAncestors.has(ref.key);
      const row = document.createElement("div");
      row.className = isRecursive ? "tree-row" : "tree-row expandable";
      const indicator = document.createElement("span");
      indicator.className = isRecursive ? "tree-leaf-dot" : "tree-chevron";
      indicator.textContent = isRecursive ? "•" : expandAll ? "▾" : "▸";
      row.appendChild(indicator);

      const labelSpan = document.createElement("span");
      labelSpan.innerHTML = renderSymbolLink(ref.mod.path, ref.item.name, ref.item);
      row.appendChild(labelSpan);

      if (ref.mod.path !== mod.path) {
        const modBadge = document.createElement("span");
        modBadge.className = "tree-badge";
        modBadge.textContent = ref.mod.path;
        row.appendChild(modBadge);
      }

      if (isRecursive) {
        const recBadge = document.createElement("span");
        recBadge.className = "tree-badge recursive";
        recBadge.textContent = "↺ recursive";
        row.appendChild(recBadge);
        li.appendChild(row);
        return li;
      }

      const childWrap = document.createElement("div");
      childWrap.className = "tree-children";
      let populated = false;
      const setOpen = (open) => {
        if (open && !populated) {
          childWrap.appendChild(createTreeElements(ref, parentAncestors, expandAll));
          populated = true;
        }
        childWrap.hidden = !open;
        indicator.textContent = open ? "▾" : "▸";
      };

      row.addEventListener("click", (event) => {
        if (event.target.closest("a")) return;
        setOpen(childWrap.hidden);
      });

      li.appendChild(row);
      li.appendChild(childWrap);
      setOpen(expandAll);
      return li;
    };

    const buildFieldNode = (field, ownerMod, parentAncestors) => {
      const li = document.createElement("li");
      li.className = "tree-node";
      const refs = findExpandableTypeRefs(field.typeExpr, ownerMod);
      const singleRef = refs.length === 1 ? refs[0] : null;
      const isSingleRecursive = singleRef ? parentAncestors.has(singleRef.key) : false;
      const isExpandable = refs.length > 0 && !isSingleRecursive;

      const row = document.createElement("div");
      row.className = isExpandable ? "tree-row expandable" : "tree-row";

      const indicator = document.createElement("span");
      indicator.className = isExpandable ? "tree-chevron" : "tree-leaf-dot";
      indicator.textContent = isExpandable ? (expandAll ? "▾" : "▸") : "•";
      row.appendChild(indicator);

      const fieldName = document.createElement("span");
      fieldName.className = "tree-field-name";
      fieldName.textContent = `${field.name}:`;
      row.appendChild(fieldName);

      const typeSpan = document.createElement("span");
      typeSpan.className = "tree-type-expr";
      typeSpan.innerHTML = highlightSignature(field.typeExpr, ownerMod);
      row.appendChild(typeSpan);

      if (singleRef && singleRef.mod.path !== ownerMod.path) {
        const modBadge = document.createElement("span");
        modBadge.className = "tree-badge";
        modBadge.textContent = singleRef.mod.path;
        row.appendChild(modBadge);
      }

      if (isSingleRecursive) {
        const recBadge = document.createElement("span");
        recBadge.className = "tree-badge recursive";
        recBadge.textContent = "↺ recursive";
        row.appendChild(recBadge);
        li.appendChild(row);
        return li;
      }

      if (!isExpandable) {
        li.appendChild(row);
        return li;
      }

      const childWrap = document.createElement("div");
      childWrap.className = "tree-children";
      let populated = false;
      const setOpen = (open) => {
        if (open && !populated) {
          if (singleRef) {
            childWrap.appendChild(createTreeElements(singleRef, parentAncestors, expandAll));
          } else {
            const multiUl = document.createElement("ul");
            multiUl.className = "type-tree";
            for (const ref of refs) {
              multiUl.appendChild(buildTypeRefNode(ref, parentAncestors));
            }
            childWrap.appendChild(multiUl);
          }
          populated = true;
        }
        childWrap.hidden = !open;
        indicator.textContent = open ? "▾" : "▸";
      };

      row.addEventListener("click", (event) => {
        if (event.target.closest("a")) return;
        setOpen(childWrap.hidden);
      });

      li.appendChild(row);
      li.appendChild(childWrap);
      setOpen(expandAll);
      return li;
    };

    if (structure.form === "record") {
      for (const field of structure.fields) {
        ul.appendChild(buildFieldNode(field, mod, nextAncestors));
      }
    } else if (structure.form === "variants") {
      for (const variant of structure.variants) {
        const li = document.createElement("li");
        li.className = "tree-node";
        const hasFields = variant.fields.length > 0;
        const row = document.createElement("div");
        row.className = hasFields ? "tree-row expandable" : "tree-row";

        const indicator = document.createElement("span");
        indicator.className = hasFields ? "tree-chevron" : "tree-leaf-dot";
        indicator.textContent = hasFields ? (expandAll ? "▾" : "▸") : "•";
        row.appendChild(indicator);

        const bar = document.createElement("span");
        bar.className = "tree-variant-bar";
        bar.textContent = "|";
        row.appendChild(bar);

        if (variant.isIndirect) {
          const ind = document.createElement("span");
          ind.className = "tok-kw";
          ind.textContent = "indirect";
          row.appendChild(ind);
        }

        const vName = document.createElement("span");
        vName.className = "tree-variant-name";
        vName.textContent = variant.name;
        row.appendChild(vName);

        if (!hasFields) {
          li.appendChild(row);
          ul.appendChild(li);
          continue;
        }

        const summary = document.createElement("span");
        summary.className = "tree-type-expr";
        summary.textContent = `(${variant.fields.map((f) => f.name).join(", ")})`;
        row.appendChild(summary);

        const childWrap = document.createElement("div");
        childWrap.className = "tree-children";
        let populated = false;
        const setOpen = (open) => {
          if (open && !populated) {
            const fieldsUl = document.createElement("ul");
            fieldsUl.className = "type-tree";
            for (const field of variant.fields) {
              fieldsUl.appendChild(buildFieldNode(field, mod, nextAncestors));
            }
            childWrap.appendChild(fieldsUl);
            populated = true;
          }
          childWrap.hidden = !open;
          summary.hidden = open;
          indicator.textContent = open ? "▾" : "▸";
        };

        row.addEventListener("click", (event) => {
          if (event.target.closest("a")) return;
          setOpen(childWrap.hidden);
        });

        li.appendChild(row);
        li.appendChild(childWrap);
        setOpen(expandAll);
        ul.appendChild(li);
      }
    }

    return ul;
  };

  const renderModuleDoc = (modPath, targetItemName = null) => {
    const mod = moduleMap.get(modPath);
    if (!mod) {
      renderPackagesGraph();
      return;
    }
    stdToggleWrap.hidden = true;
    document.body.classList.add("doc-mode");
    breadcrumbs.innerHTML = `
      <a class="nav-tab" href="#/">Packages</a>
      <span class="sep">/</span>
      <a class="nav-tab" href="#/package/${encodeURIComponent(mod.package_name)}">${escapeHtml(mod.package_name)}</a>
      <span class="sep">/</span>
      <span class="current">${escapeHtml(mod.path)}</span>`;

    const sections = [
      { key: "types", title: "Types", kinds: new Set(["type", "opaque type"]) },
      { key: "traits", title: "Traits", kinds: new Set(["trait"]) },
      { key: "capabilities", title: "Capabilities", kinds: new Set(["capability"]) },
      { key: "functions", title: "Functions", kinds: new Set(["fn"]) },
      { key: "methods", title: "Methods", kinds: new Set(["method"]) },
      { key: "constants", title: "Constants", kinds: new Set(["const"]) },
      { key: "impls", title: "Implementations", kinds: new Set(["impl"]) },
      { key: "theorems", title: "Theorems", kinds: new Set(["theorem"]) },
    ];

    const hasAnyExpandableType = mod.interface_items.some(
      (item) => item.kind === "type" && hasNestedTypes(typeStructureMap.get(`${mod.path}::${item.name}`)),
    );
    let allTreesExpanded = false;

    const mountTypeTree = (card, typeEntry, expandAllNested) => {
      let box = card.querySelector(".type-tree-box");
      if (box) box.remove();
      box = document.createElement("div");
      box.className = "type-tree-box";

      const bar = document.createElement("div");
      bar.className = "type-tree-bar";
      const label = document.createElement("span");
      label.textContent = "Expanded type tree";
      bar.appendChild(label);

      const actions = document.createElement("div");
      actions.className = "type-tree-actions";
      const expandDeepBtn = document.createElement("button");
      expandDeepBtn.type = "button";
      expandDeepBtn.className = "tree-btn tree-btn-sm";
      expandDeepBtn.textContent = "Expand all nested";
      expandDeepBtn.addEventListener("click", () => {
        mountTypeTree(card, typeEntry, true);
      });
      const collapseDeepBtn = document.createElement("button");
      collapseDeepBtn.type = "button";
      collapseDeepBtn.className = "tree-btn tree-btn-sm";
      collapseDeepBtn.textContent = "Collapse nested";
      collapseDeepBtn.addEventListener("click", () => {
        mountTypeTree(card, typeEntry, false);
      });
      actions.appendChild(expandDeepBtn);
      actions.appendChild(collapseDeepBtn);
      bar.appendChild(actions);
      box.appendChild(bar);

      box.appendChild(createTreeElements(typeEntry, new Set(), expandAllNested));
      const sigEl = card.querySelector("pre.signature");
      if (sigEl) sigEl.after(box);
      else card.appendChild(box);
    };

    const renderInterfaceSections = (query) => {
      const needle = query.trim().toLowerCase();
      let html = "";
      let totalShown = 0;
      for (const section of sections) {
        const items = mod.interface_items.filter((item) => {
          if (!section.kinds.has(item.kind)) return false;
          if (!needle) return true;
          return (
            item.name.toLowerCase().includes(needle) ||
            item.signature.toLowerCase().includes(needle)
          );
        });
        if (items.length === 0) continue;
        totalShown += items.length;
        html += `<h3 class="section-heading">${section.title} (${items.length})</h3>`;
        for (const item of items) {
          const slug = kindSlug(item.kind);
          const kindBadge = `<span class="badge kind-${slug}">${escapeHtml(item.kind)}</span>`;
          const typeEntry = item.kind === "type" ? typeStructureMap.get(`${mod.path}::${item.name}`) : null;
          const canExpand = hasNestedTypes(typeEntry);
          const expandBtnHtml = canExpand
            ? `<button type="button" class="tree-btn tree-btn-sm toggle-tree-btn" data-type-key="${escapeHtml(mod.path)}::${escapeHtml(item.name)}">▸ Expand</button>`
            : "";
          const usersHtml =
            item.used_by.length === 0
              ? ""
              : `<div class="item-users"><span class="label">Used by:</span>${item.used_by
                  .map((userMod) => renderModuleChip(userMod))
                  .join("")}</div>`;
          html += `
            <article class="item-card card-${slug}" data-item-name="${escapeHtml(item.name)}">
              <div class="item-top">
                ${kindBadge}
                <span class="item-name">${escapeHtml(item.name)}</span>
                ${expandBtnHtml}
                <span class="item-source">${escapeHtml(item.file)}:${item.line}</span>
              </div>
              <pre class="signature">${highlightSignature(item.signature, mod)}</pre>
              ${usersHtml}
            </article>`;
        }
      }
      if (totalShown === 0) {
        return '<p class="muted">No matching public definitions.</p>';
      }
      return html;
    };

    const bindTreeButtons = (container) => {
      for (const btn of container.querySelectorAll(".toggle-tree-btn")) {
        const typeKey = btn.dataset.typeKey;
        const typeEntry = typeStructureMap.get(typeKey);
        const card = btn.closest(".item-card");
        if (!typeEntry || !card) continue;
        btn.addEventListener("click", () => {
          const existing = card.querySelector(".type-tree-box");
          if (existing) {
            existing.remove();
            btn.textContent = "▸ Expand";
            btn.classList.remove("active");
          } else {
            mountTypeTree(card, typeEntry, false);
            btn.textContent = "▾ Collapse";
            btn.classList.add("active");
          }
        });
        if (allTreesExpanded) {
          mountTypeTree(card, typeEntry, true);
          btn.textContent = "▾ Collapse";
          btn.classList.add("active");
        }
      }
    };

    app.innerHTML = `
      <div class="doc-page">
        <section class="doc-card">
          <div class="doc-hero">
            <h1><span class="dot ${packageColorClass(mod.package_name)}"></span>${escapeHtml(mod.path)}</h1>
            <a class="chip" href="#/package/${encodeURIComponent(mod.package_name)}">View ${escapeHtml(mod.package_name)} module graph</a>
          </div>
          <div class="doc-meta">
            <span>Package: ${renderPackageChip(mod.package_name)}</span>
            <span>Lines: <code>${mod.line_count}</code></span>
            <span>Directory: <code>${escapeHtml(mod.directory)}</code></span>
            <span>Files: ${mod.files.map((f) => `<code>${escapeHtml(f)}</code>`).join(", ")}</span>
          </div>
        </section>

        <section class="relations-grid">
          <div class="doc-card relation-box">
            <h2><span class="dependency-key">Imports &amp; Uses</span></h2>
            <div class="relation-sub">Imports (${mod.imports.length})</div>
            ${renderChipList(mod.imports, (m) => renderModuleChip(m, !moduleMap.has(m)))}
            <div class="relation-sub">Uses (${mod.uses.length} ${mod.uses.length === 1 ? "module" : "modules"})</div>
            ${renderUsesTable(mod.uses)}
          </div>
          <div class="doc-card relation-box">
            <h2><span class="dependent-key">Imported By &amp; Used By</span></h2>
            <div class="relation-sub">Imported by (${mod.imported_by.length})</div>
            ${renderChipList(mod.imported_by, (m) => renderModuleChip(m))}
            <div class="relation-sub">Used by (${mod.used_by.length} ${mod.used_by.length === 1 ? "module" : "modules"})</div>
            ${renderUsesTable(mod.used_by, mod.path)}
          </div>
        </section>

        <section class="doc-card">
          <div class="interface-header">
            <h2>Public Interface (${mod.interface_items.length})</h2>
            <div class="interface-controls">
              ${hasAnyExpandableType ? '<button type="button" id="expand-all-trees" class="tree-btn">▸ Expand all</button>' : ""}
              <input id="filter-interface" type="search" placeholder="Filter definitions" autocomplete="off" aria-label="Filter definitions"/>
            </div>
          </div>
          <div id="interface-list">${renderInterfaceSections("")}</div>
        </section>
      </div>`;

    const filterInput = document.getElementById("filter-interface");
    const interfaceList = document.getElementById("interface-list");
    bindTreeButtons(interfaceList);

    const expandAllBtn = document.getElementById("expand-all-trees");
    if (expandAllBtn) {
      expandAllBtn.addEventListener("click", () => {
        allTreesExpanded = !allTreesExpanded;
        expandAllBtn.textContent = allTreesExpanded ? "▾ Collapse all" : "▸ Expand all";
        expandAllBtn.classList.toggle("active", allTreesExpanded);
        for (const btn of interfaceList.querySelectorAll(".toggle-tree-btn")) {
          const typeKey = btn.dataset.typeKey;
          const typeEntry = typeStructureMap.get(typeKey);
          const card = btn.closest(".item-card");
          if (!typeEntry || !card) continue;
          const existing = card.querySelector(".type-tree-box");
          if (allTreesExpanded) {
            mountTypeTree(card, typeEntry, true);
            btn.textContent = "▾ Collapse";
            btn.classList.add("active");
          } else {
            if (existing) existing.remove();
            btn.textContent = "▸ Expand";
            btn.classList.remove("active");
          }
        }
      });
    }

    filterInput.addEventListener("input", () => {
      interfaceList.innerHTML = renderInterfaceSections(filterInput.value);
      bindTreeButtons(interfaceList);
    });

    if (targetItemName) {
      const targetCard = [...interfaceList.querySelectorAll(".item-card")].find(
        (card) => card.dataset.itemName === targetItemName,
      );
      if (targetCard) {
        targetCard.classList.add("target-highlight");
        requestAnimationFrame(() => {
          targetCard.scrollIntoView({ behavior: "smooth", block: "center" });
        });
      }
    }
  };

  const route = () => {
    const hash = location.hash || "#/";
    if (hash.startsWith("#/package/")) {
      const name = decodeURIComponent(hash.slice("#/package/".length));
      renderPackageModulesGraph(name);
      return;
    }
    if (hash.startsWith("#/module/")) {
      const rest = hash.slice("#/module/".length);
      const queryIndex = rest.indexOf("?item=");
      if (queryIndex >= 0) {
        const path = decodeURIComponent(rest.slice(0, queryIndex));
        const itemName = decodeURIComponent(rest.slice(queryIndex + 6));
        renderModuleDoc(path, itemName);
      } else {
        renderModuleDoc(decodeURIComponent(rest), null);
      }
      return;
    }
    if (hash === "#/modules") {
      renderAllModulesGraph();
      return;
    }
    renderPackagesGraph();
  };

  stdToggle.addEventListener("change", route);
  window.addEventListener("hashchange", route);
  populateSearch();
  route();
})();