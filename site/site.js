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

document.querySelectorAll("pre.command, pre.commands").forEach(addCopyButton);
document.querySelectorAll(".tabset").forEach(initializeTabset);
trackGuideContents();
