{{flutter_js}}
{{flutter_build_config}}

// Sense serviceWorkerSettings: el de Flutter només es desregistra a si mateix.
// El que fa obrir l'app sense xarxa és sw.js (es registra a index.html).
_flutter.loader.load();
