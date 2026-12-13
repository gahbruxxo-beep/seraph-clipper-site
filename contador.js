// contador.js — conta visitas e downloads do visusclipper.online, SEM cookies e sem dados pessoais.
// Manda só contagens anônimas ("alguém viu a página X", "alguém baixou Y") para o banco do Visus;
// os números aparecem no painel do Visus Clipper (tela Estatísticas).
(function () {
  'use strict';
  var URL_RPC = 'https://ivczfmvlrbyyrlffhjmt.supabase.co/rest/v1/rpc/visus_contar';
  var CHAVE = 'sb_publishable_R8qHo5cBc4obChEG3rT5oQ_CN-NhjzN'; // chave pública (só pode chamar a função de contar)
  if (navigator.webdriver || /bot|crawl|spider|slurp|preview/i.test(navigator.userAgent)) return;

  function limpo(s) { return String(s || '').toLowerCase().replace(/[^a-z0-9._/-]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 60); }
  function enviar(chaves) {
    chaves = chaves.filter(Boolean).slice(0, 8);
    if (!chaves.length) return;
    try {
      fetch(URL_RPC, {
        method: 'POST', keepalive: true, mode: 'cors', credentials: 'omit',
        headers: { apikey: CHAVE, 'Content-Type': 'application/json' },
        body: JSON.stringify({ p_chaves: chaves })
      }).catch(function () {});
    } catch (e) { /* sem contagem não atrapalha o site */ }
  }

  // ---- visita
  var arq = location.pathname.split('/').pop() || 'index.html';
  var pagina = limpo(arq.replace(/\.html?$/, '')) || 'inicio';
  if (pagina === 'index') pagina = 'inicio';
  var celular = /Android|iPhone|iPad|Mobile/i.test(navigator.userAgent);
  var chaves = ['v:' + pagina, 'm:' + (celular ? 'celular' : 'pc')];
  var ref = '';
  try { ref = document.referrer ? new URL(document.referrer).hostname : ''; } catch (e) { ref = ''; }
  if (ref !== location.hostname) {           // navegar dentro do site não conta como "origem"
    var origens = [
      ['google.com', 'google'], ['google.com.br', 'google'], ['bing.com', 'bing'],
      ['instagram.com', 'instagram'], ['facebook.com', 'facebook'], ['fb.com', 'facebook'],
      ['youtube.com', 'youtube'], ['youtu.be', 'youtube'], ['tiktok.com', 'tiktok'],
      ['t.co', 'x'], ['twitter.com', 'x'], ['x.com', 'x'], ['whatsapp.com', 'whatsapp'],
      ['wa.me', 'whatsapp'], ['kick.com', 'kick'], ['twitch.tv', 'twitch'],
      ['radiowebzs.com.br', 'radio-rdw'], ['voxvisus.duckdns.org', 'voxvisus'], ['github.com', 'github']
    ];
    var origem = ref ? 'outro' : 'direto';
    for (var i = 0; i < origens.length; i++) {
      var dominio = origens[i][0];
      if (ref === dominio || ref.endsWith('.' + dominio)) { origem = origens[i][1]; break; }
    }
    chaves.push('o:' + origem);
  }
  try {                                      // visitante do dia: só um aviso "já contei hoje" no aparelho
    var partes = new Intl.DateTimeFormat('en', { timeZone: 'America/Sao_Paulo', year: 'numeric', month: '2-digit', day: '2-digit' }).formatToParts(new Date());
    var hoje = ['year', 'month', 'day'].map(function (t) { return partes.find(function (p) { return p.type === t; }).value; }).join('-');
    if (localStorage.getItem('visus_contado') !== hoje) {
      localStorage.setItem('visus_contado', hoje);
      chaves.push('u:site');
    }
  } catch (e) { /* navegador sem armazenamento: só não conta como visitante novo */ }
  enviar(chaves);

  // ---- projetos vistos (cada seção da página inicial que a pessoa rolou até ver), uma vez por visita
  if ('IntersectionObserver' in window) {
    var vistos = {};
    var obs = new IntersectionObserver(function (itens) {
      itens.forEach(function (it) {
        var id = it.target.id;
        if (it.isIntersecting && !vistos[id]) { vistos[id] = 1; enviar(['s:' + limpo(id)]); obs.unobserve(it.target); }
      });
    }, { threshold: 0.35 });
    document.querySelectorAll('section[id]').forEach(function (s) { obs.observe(s); });
  }

  // ---- downloads e links para os projetos
  var NOMES = [[/VisusClipper\.zip/i, 'clipper'], [/Atualizar-Clipper/i, 'clipper-atualizador'],
    [/VisusTV\.apk/i, 'visustv-android'], [/RokuVisusTV/i, 'visustv-roku'], [/VisusTV-PC/i, 'visustv-pc'],
    [/Wattcha-Instalador/i, 'wattcha'], [/\.apk$/i, 'outro-apk']];
  document.addEventListener('click', function (ev) {
    var a = ev.target.closest && ev.target.closest('a[href]');
    if (!a) return;
    var nome = a.getAttribute('data-download');
    if (nome && ['clipper', 'clipper-atualizador', 'visustv-android', 'visustv-roku', 'visustv-pc', 'wattcha'].includes(nome)) {
      enviar(['d:' + nome]); // registra início do download por clique, não conclusão
      return;
    }
    var href = a.getAttribute('href') || '';
    for (var i = 0; i < NOMES.length; i++) if (NOMES[i][0].test(href)) { enviar(['d:' + NOMES[i][1]]); return; }
    var host = '';
    try { host = new URL(a.href).hostname; } catch (e) { return; }
    if (host && host !== location.hostname) {
      var proj = (host === 'radiowebzs.com.br' || host === 'www.radiowebzs.com.br') ? 'radio-rdw' : host === 'voxvisus.duckdns.org' ? 'voxvisus' : host === 'painel.visusclipper.online' ? 'painel-clipper' : '';
      if (proj) enviar(['l:' + proj]);
    }
  }, true);
})();
