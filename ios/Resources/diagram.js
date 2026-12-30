// Dibuja un diagrama en #d y devuelve su tamaño natural y el SVG resultante. Lo llama DiagramWebView; `mermaid` viene de mermaid.min.js.
async function drawDiagram(kind, source, colors) {
  const box = document.getElementById('d');
  for (const [name, value] of Object.entries(colors)) document.documentElement.style.setProperty('--' + name, value);
  if (kind === 'mermaid') {
    mermaid.initialize({
      startOnLoad: false, securityLevel: 'strict', theme: 'base', fontFamily: '-apple-system, system-ui, sans-serif',
      themeVariables: {
        darkMode: colors.dark === '1', background: colors.bg, primaryColor: colors.surface, primaryTextColor: colors.fg,
        primaryBorderColor: colors.muted, secondaryColor: colors.surface, tertiaryColor: colors.bg, lineColor: colors.muted,
        textColor: colors.fg, edgeLabelBackground: colors.bg, noteBkgColor: colors.surface, noteTextColor: colors.fg,
      },
    });
    // De izquierda a derecha no cabe en un móvil: las letras quedarían ilegibles.
    source = source.replace(/^(\s*(?:flowchart|graph)\s+)(?:LR|RL)\b/m, '$1TB');
    source = (await mermaid.render('diagrama', source)).svg;
  }
  box.innerHTML = source;
  const svg = box.querySelector('svg');
  if (!svg) throw new Error('sin svg');
  let size = svg.viewBox.baseVal;
  if (!size || !size.width || !size.height) {
    const r = svg.getBoundingClientRect();
    svg.setAttribute('viewBox', `0 0 ${r.width} ${r.height}`);
    size = r;
  }
  const { width, height } = size;
  svg.removeAttribute('width');
  svg.removeAttribute('height');
  svg.style.cssText += ';width:100%;height:100%;max-width:none;display:block';
  return { width, height, svg: box.innerHTML };
}
