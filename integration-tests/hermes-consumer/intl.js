// What ECMA-402 gives an application on every role, one result a line.
// Each is output CLDR has kept stable since ICU 74, so intl.expected holds
// for macOS's Foundation and for every ICU a Linux host may carry.
(function () {
  var instant = Date.UTC(2020, 0, 1, 23, 30);
  var words = ["Ärger", "Afrika", "Zebra", "Aepfel", "Adler", "Äpfel"];
  function sorted(locale) {
    return words.slice().sort(new Intl.Collator(locale).compare).join(" ");
  }
  return [
    new Intl.NumberFormat("en-US").format(1234567.891),
    new Intl.NumberFormat("de-DE").format(1234567.891),
    new Intl.NumberFormat("en-US", {style: "percent"}).format(0.26),
    new Intl.NumberFormat("de-DE", {style: "percent"}).format(0.26),
    new Intl.DateTimeFormat("en-US", {timeZone: "America/New_York"}).format(instant),
    new Intl.DateTimeFormat("de-DE", {timeZone: "Asia/Tokyo"}).format(instant),
    new Intl.DateTimeFormat("en-US", {timeZone: "UTC", dateStyle: "full"}).format(instant),
    new Intl.DateTimeFormat("de-DE", {
      timeZone: "Europe/Berlin", weekday: "long", day: "numeric", month: "long", year: "numeric",
    }).format(instant),
    new Intl.DateTimeFormat("de-DE", {
      timeZone: "Europe/Berlin", hour: "2-digit", minute: "2-digit",
    }).format(instant),
    "Iiıİ".toLocaleUpperCase("tr"),
    "Iiıİ".toLocaleLowerCase("tr"),
    "Iiıİ".toLocaleUpperCase("en"),
    sorted("de"),
    sorted("de-u-co-phonebk"),
  ].join("\n")
    // Name the spaces an editor shows as an ordinary one.
    .replace(/\u00a0/g, "[NBSP]")
    .replace(/\u202f/g, "[NNBSP]");
})()
