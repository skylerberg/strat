function addCopyButton(command) {
  const button = document.createElement("button");
  button.type = "button";
  button.className = "copy";
  button.textContent = "Copy";
  button.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(command.textContent.trim());
      button.textContent = "Copied";
    } catch {
      button.textContent = "Select and copy";
    }
    setTimeout(() => {
      button.textContent = "Copy";
    }, 2000);
  });
  command.parentElement.append(button);
}

function makeTabs(gallery) {
  const panels = Array.from(gallery.querySelectorAll(":scope > .case"));
  const list = document.createElement("div");
  list.className = "tabs";
  list.setAttribute("role", "tablist");
  list.setAttribute("aria-label", "Programs that strat check rejects");

  const tabs = panels.map((panel) => {
    const tab = document.createElement("button");
    tab.type = "button";
    tab.id = `${panel.id}-tab`;
    tab.textContent = panel.querySelector("h3").textContent;
    tab.setAttribute("role", "tab");
    tab.setAttribute("aria-controls", panel.id);
    panel.setAttribute("role", "tabpanel");
    panel.setAttribute("aria-labelledby", tab.id);
    list.append(tab);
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

  list.addEventListener("click", (event) => {
    const index = tabs.indexOf(event.target);
    if (index >= 0) {
      select(index);
    }
  });

  list.addEventListener("keydown", (event) => {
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

  gallery.prepend(list);
  gallery.classList.add("tabbed");
  select(0);
}

document.querySelectorAll("pre.command").forEach(addCopyButton);
document.querySelectorAll(".gallery").forEach(makeTabs);
