// revela as seções ao rolar e marca o item do menu da seção visível
(function () {
  var els = document.querySelectorAll('.revela');
  if (!('IntersectionObserver' in window) || window.matchMedia?.('(prefers-reduced-motion: reduce)').matches) {
    els.forEach(function (e) { e.classList.add('visivel'); });
    return;
  }
  var io = new IntersectionObserver(function (es) {
    es.forEach(function (e) {
      if (e.isIntersecting) { e.target.classList.add('visivel'); io.unobserve(e.target); }
    });
  }, { threshold: 0.15 });
  els.forEach(function (e) { io.observe(e); });
  document.documentElement.classList.add('com-revelacao');

  var links = document.querySelectorAll('.topo nav a');
  var nav = new IntersectionObserver(function (es) {
    es.forEach(function (e) {
      if (!e.isIntersecting) return;
      links.forEach(function (a) { a.classList.toggle('ativo', a.getAttribute('href') === '#' + e.target.id); });
    });
  }, { rootMargin: '-45% 0px -50% 0px' });
  document.querySelectorAll('.projeto').forEach(function (s) { nav.observe(s); });
})();


(function () {
  const box = document.querySelector('[data-versao-clipper]');
  if (!box) return;
  fetch('./clipper/versao.json', { cache: 'no-cache' }).then((r) => {
    if (!r.ok) throw new Error('versao');
    return r.json();
  }).then((v) => {
    if (!/^\d{4}\.\d{2}\.\d{2}\.\d{4,6}$/.test(v.versao) || !/^[a-f0-9]{64}$/i.test(v.sha256)) return;
    const dia = String(v.versao).split('.').slice(0, 3).reverse().join('/');
    document.querySelector('[data-clipper-atual]').textContent = 'Versão ' + v.versao + ', publicada em ' + dia + '.';
    document.querySelector('[data-clipper-notas]').textContent = v.notas || '';
    document.querySelector('[data-clipper-hash]').textContent = v.sha256;
    box.hidden = false;
  }).catch(() => { /* o download continua acessível sem metadados dinâmicos */ });
})();
