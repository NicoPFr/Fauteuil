(() => {
  'use strict';

  // Gregorian Easter, expressed as a UTC calendar day so DST cannot shift the offsets.
  function easterDay(year) {
    const goldenNumber = year % 19;
    const century = Math.floor(year / 100);
    const centuryYear = year % 100;
    const solarCorrection = Math.floor(century / 4);
    const lunarCorrection = Math.floor((century - Math.floor((century + 8) / 25) + 1) / 3);
    const moon = (19 * goldenNumber + century - solarCorrection - lunarCorrection + 15) % 30;
    const sunday = (32 + 2 * (century % 4) + 2 * Math.floor(centuryYear / 4)
      - moon - (centuryYear % 4)) % 7;
    const correction = Math.floor((goldenNumber + 11 * moon + 22 * sunday) / 451);
    const marchDay = moon + sunday - 7 * correction + 114;
    return Date.UTC(year, Math.floor(marchDay / 31) - 1, marchDay % 31 + 1);
  }

  function calendarTheme(date) {
    const month = date.getMonth() + 1;
    const day = date.getDate();
    if ((month === 12 && day >= 29) || (month === 1 && day <= 2)) return 'newyear';
    if (month === 12 && day >= 15) return 'christmas';
    if (month === 10 && day >= 25) return 'halloween';
    if (month === 6 && day >= 19 && day <= 21) return 'music';
    if (month === 7 && day >= 12 && day <= 14) return 'bastille';
    if (month === 2 && day >= 12 && day <= 14) return 'valentine';
    if (month >= 2 && month <= 4) {
      const year = date.getFullYear();
      const daysToEaster = (easterDay(year) - Date.UTC(year, month - 1, day)) / 86400000;
      if (daysToEaster >= -1 && daysToEaster <= 2) return 'easter';
      if (daysToEaster >= 47 && daysToEaster <= 50) return 'carnival';
    }
    if (month === 1 && day >= 22 && day <= 28) return 'deco';
    if (month === 8 && day >= 10 && day <= 13) return 'starlight';
    if (month === 8 && day >= 22 && day <= 28) return 'neon';
    if (month >= 3 && month <= 5) return 'spring';
    if (month >= 6 && month <= 8) return 'summer';
    if (month >= 9 && month <= 11) return 'autumn';
    return 'winter';
  }

  let timer;
  function applyAppearance() {
    const current = new Date();
    const theme = calendarTheme(current);
    const hour = current.getHours();
    const light = hour < 8 || hour >= 19 ? 'evening' : 'day';
    document.documentElement.dataset.ambienceLight = light;
    if (document.documentElement.dataset.appearance !== theme) {
      document.documentElement.dataset.appearance = theme;
      document.dispatchEvent(new Event('appearancechange'));
    }
    clearTimeout(timer);
    const nextHour = new Date(current);
    nextHour.setHours(hour + 1, 0, 0, 0);
    timer = setTimeout(applyAppearance, nextHour - current);
  }

  applyAppearance();
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden) applyAppearance();
  });
})();
