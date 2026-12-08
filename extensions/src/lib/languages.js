// Languages the API translates between (backend LANGUAGE_NAMES, UndersongCore.SongLanguage).
globalThis.LANGUAGES = [
  { code: "en", name: "English", native: "English" },
  { code: "ur", name: "Urdu", native: "اردو", rtl: true },
  { code: "hi", name: "Hindi", native: "हिन्दी" },
  { code: "pa", name: "Punjabi", native: "ਪੰਜਾਬੀ" },
  { code: "ar", name: "Arabic", native: "العربية", rtl: true },
  { code: "fa", name: "Farsi", native: "فارسی", rtl: true },
  { code: "es", name: "Spanish", native: "Español" },
  { code: "fr", name: "French", native: "Français" },
  { code: "pt", name: "Portuguese", native: "Português" },
  { code: "tr", name: "Turkish", native: "Türkçe" },
  { code: "ru", name: "Russian", native: "Русский" },
  { code: "uz", name: "Uzbek", native: "Oʻzbekcha" },
  { code: "id", name: "Indonesian", native: "Bahasa Indonesia" },
  { code: "ko", name: "Korean", native: "한국어" },
  { code: "ja", name: "Japanese", native: "日本語" },
  { code: "zh", name: "Chinese", native: "中文" },
];

/** The browser's own language when the API knows it, else English. */
globalThis.defaultTargetLanguage = () => {
  const ui = (globalThis.navigator?.language || "en").slice(0, 2).toLowerCase();
  return LANGUAGES.some((l) => l.code === ui) ? ui : "en";
};

/** Settings shared by the popup, the options page and the overlay (storage key "settings"). */
globalThis.DEFAULT_SETTINGS = {
  target: null,            // translate into (null: the browser's language)
  spoken: "auto",          // Capiche: the language being spoken, as a hint for the listener
  original: true,          // layers shown in the overlay
  karaoke: true,
  translation: true,
  autoStart: true,         // show the overlay by itself on the supported sites
  communityLyrics: true,   // UnderSong: look the lyrics up on LRCLIB
  listen: true,            // hear the video's sound when it has no captions or lyrics
  theme: "glass",          // glass | night | daylight
  textScale: 1,
};
