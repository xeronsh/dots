.pragma library

// Chinese Perpetual Calendar (1900-01-31 to 2100-12-31):
// - Lunar date from GB/T 33661-2017 table
// - 24 Solar Terms solved astronomically via Meeus apparent solar longitude (CST UTC+8)
// - GanZhi year/month, Zodiac, Traditional & Solar Festivals.

var LUNAR_INFO = [
    0x04bd8,0x04ae0,0x0a570,0x054d5,0x0d260,0x0d950,0x16554,0x056a0,0x09ad0,0x055d2,
    0x04ae0,0x0a5b6,0x0a4d0,0x0d250,0x1d255,0x0b540,0x0d6a0,0x0ada2,0x095b0,0x14977,
    0x04970,0x0a4b0,0x0b4b5,0x06a50,0x06d40,0x1ab54,0x02b60,0x09570,0x052f2,0x04970,
    0x06566,0x0d4a0,0x0ea50,0x06e95,0x05ad0,0x02b60,0x186e3,0x092e0,0x1c8d7,0x0c950,
    0x0d4a0,0x1d8a6,0x0b550,0x056a0,0x1a5b4,0x025d0,0x092d0,0x0d2b2,0x0a950,0x0b557,
    0x06ca0,0x0b550,0x15355,0x04da0,0x0a5b0,0x14573,0x052b0,0x0a9a8,0x0e950,0x06aa0,
    0x0aea6,0x0ab50,0x04b60,0x0aae4,0x0a570,0x05260,0x0f263,0x0d950,0x05b57,0x056a0,
    0x096d0,0x04dd5,0x04ad0,0x0a4d0,0x0d4d4,0x0d250,0x0d558,0x0b540,0x0b6a0,0x195a6,
    0x095b0,0x049b0,0x0a974,0x0a4b0,0x0b27a,0x06a50,0x06d40,0x0af46,0x0ab60,0x09570,
    0x04af5,0x04970,0x064b0,0x074a3,0x0ea50,0x06b58,0x05ac0,0x0ab60,0x096d5,0x092e0,
    0x0c960,0x0d954,0x0d4a0,0x0da50,0x07552,0x056a0,0x0abb7,0x025d0,0x092d0,0x0cab5,
    0x0a950,0x0b4a0,0x0baa4,0x0ad50,0x055d9,0x04ba0,0x0a5b0,0x15176,0x052b0,0x0a930,
    0x07954,0x06aa0,0x0ad50,0x05b52,0x04b60,0x0a6e6,0x0a4e0,0x0d260,0x0ea65,0x0d530,
    0x05aa0,0x076a3,0x096d0,0x04afb,0x04ad0,0x0a4d0,0x1d0b6,0x0d250,0x0d520,0x0dd45,
    0x0b5a0,0x056d0,0x055b2,0x049b0,0x0a577,0x0a4b0,0x0aa50,0x1b255,0x06d20,0x0ada0,
    0x14b63,0x09370,0x049f8,0x04970,0x064b0,0x168a6,0x0ea50,0x06b20,0x1a6c4,0x0aae0,
    0x0a2e0,0x0d2e3,0x0c960,0x0d557,0x0d4a0,0x0da50,0x05d55,0x056a0,0x0a6d0,0x055d4,
    0x052d0,0x0a9b8,0x0a950,0x0b4a0,0x0b6a6,0x0ad50,0x055a0,0x0aba4,0x0a5b0,0x052b0,
    0x0b273,0x06930,0x07337,0x06aa0,0x0ad50,0x14b55,0x04b60,0x0a570,0x054e4,0x0d160,
    0x0e968,0x0d520,0x0daa0,0x16aa6,0x056d0,0x04ae0,0x0a9d4,0x0a2d0,0x0d150,0x0f252,
    0x0d520
];

var STEMS = ["甲", "乙", "丙", "丁", "戊", "己", "庚", "辛", "壬", "癸"];
var BRANCHES = ["子", "丑", "寅", "卯", "辰", "巳", "午", "未", "申", "酉", "戌", "亥"];
var ZODIAC = ["鼠", "牛", "虎", "兔", "龙", "蛇", "马", "羊", "猴", "鸡", "狗", "猪"];
var LUNAR_MONTHS = ["正", "二", "三", "四", "五", "六", "七", "八", "九", "十", "冬", "腊"];
var LUNAR_DAYS = [
    "", "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
    "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
    "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十"
];
var WEEKDAYS = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"];

// Ordered starting from 小寒 (285 deg) through 冬至 (270 deg)
var SOLAR_TERMS = [
    "小寒", "大寒", "立春", "雨水", "惊蛰", "春分",
    "清明", "谷雨", "立夏", "小满", "芒种", "夏至",
    "小暑", "大暑", "立秋", "处暑", "白露", "秋分",
    "寒露", "霜降", "立冬", "小雪", "大雪", "冬至"
];

var SOLAR_FESTIVALS = {
    "1-1": "元旦",
    "2-14": "情人节",
    "5-1": "劳动节",
    "6-1": "儿童节",
    "10-1": "国庆节",
    "12-25": "圣诞"
};

var LUNAR_FESTIVALS = {
    "1-1": "春节",
    "1-15": "元宵",
    "2-2": "龙抬头",
    "5-5": "端午",
    "7-7": "七夕",
    "7-15": "中元",
    "8-15": "中秋",
    "9-9": "重阳",
    "12-8": "腊八",
    "12-23": "小年"
};

var _termCache = {};

function leapMonth(y) {
    return LUNAR_INFO[y - 1900] & 0xf;
}

function leapDays(y) {
    if (leapMonth(y)) return (LUNAR_INFO[y - 1900] & 0x10000) ? 30 : 29;
    return 0;
}

function monthDays(y, m) {
    return (LUNAR_INFO[y - 1900] & (0x10000 >> m)) ? 30 : 29;
}

function lunarYearDays(y) {
    var sum = 348;
    for (var i = 0x8000; i > 0x8; i >>= 1) {
        sum += (LUNAR_INFO[y - 1900] & i) ? 1 : 0;
    }
    return sum + leapDays(y);
}

// Meeus Ch.25 apparent solar ecliptic longitude (degrees, 0..360) for Julian Ephemeris Day
function apparentSolarLongitude(jde) {
    var T = (jde - 2451545.0) / 36525.0;
    var T2 = T * T;
    var T3 = T2 * T;
    var L0 = (280.46646 + 36000.76983 * T + 0.0003032 * T2) % 360;
    if (L0 < 0) L0 += 360;
    var M = (357.52911 + 35999.05029 * T - 0.0001537 * T2) * Math.PI / 180.0;
    var C = (1.914602 - 0.004817 * T - 0.000014 * T2) * Math.sin(M)
          + (0.019993 - 0.000101 * T) * Math.sin(2 * M)
          + 0.000289 * Math.sin(3 * M);
    var sunTrueLon = L0 + C;
    var omega = (125.04 - 1934.136 * T) * Math.PI / 180.0;
    var lambda = sunTrueLon - 0.00569 - 0.00478 * Math.sin(omega);
    lambda = lambda % 360;
    if (lambda < 0) lambda += 360;
    return lambda;
}

// Approximate Delta-T (TT - UT) in seconds for 1900-2100 (Espenak & Meeus)
function deltaTSec(y) {
    if (y >= 2005 && y <= 2050) {
        var t = y - 2000;
        return 62.92 + 0.32217 * t + 0.005589 * t * t;
    }
    if (y > 2050) {
        var u = (y - 1820) / 100.0;
        return -20 + 32 * u * u - 0.5628 * (2150 - y);
    }
    var k = y - 1900;
    return 0.63 * k;
}

function solarTermDay(y, n) {
    var key = y + "-" + n;
    if (_termCache[key]) return _termCache[key];

    var targetLon = (285 + n * 15) % 360;
    // Initial guess: ~Jan 6 + n * 15.2184 days
    var approxUnixMs = Date.UTC(y, 0, 6, 0, 0, 0) + n * 15.218425 * 86400000;
    var jde = approxUnixMs / 86400000.0 + 2440587.5;

    for (var iter = 0; iter < 6; iter++) {
        var lon = apparentSolarLongitude(jde);
        var diff = targetLon - lon;
        if (diff > 180) diff -= 360;
        if (diff < -180) diff += 360;
        jde += diff * (365.2422 / 360.0);
        if (Math.abs(diff) < 1e-6) break;
    }

    // Convert JDE (TT) -> UTC -> China Standard Time (UTC+8)
    var utJd = jde - deltaTSec(y) / 86400.0;
    var cstMs = (utJd - 2440587.5) * 86400000.0 + 8 * 3600000.0;
    var cst = new Date(cstMs);
    var res = {
        year: cst.getUTCFullYear(),
        month: cst.getUTCMonth() + 1,
        day: cst.getUTCDate(),
        utcDayNum: Math.floor(Date.UTC(cst.getUTCFullYear(), cst.getUTCMonth(), cst.getUTCDate()) / 86400000)
    };
    _termCache[key] = res;
    return res;
}

function getSolarTerm(y, m, d) {
    var idx1 = (m - 1) * 2;
    var idx2 = idx1 + 1;
    var t1 = solarTermDay(y, idx1);
    if (t1.month === m && t1.day === d) return SOLAR_TERMS[idx1];
    var t2 = solarTermDay(y, idx2);
    if (t2.month === m && t2.day === d) return SOLAR_TERMS[idx2];
    return "";
}

function getNextSolarTerm(y, m, d) {
    var cur = Math.floor(Date.UTC(y, m - 1, d) / 86400000);
    for (var n = 0; n < 24; n++) {
        var t = solarTermDay(y, n);
        if (t.utcDayNum > cur) {
            return { name: SOLAR_TERMS[n], days: t.utcDayNum - cur };
        }
    }
    var nextFirst = solarTermDay(y + 1, 0);
    return { name: SOLAR_TERMS[0], days: nextFirst.utcDayNum - cur };
}

function ganZhiYear(ly) {
    var idx = (ly - 4) % 60;
    if (idx < 0) idx += 60;
    return STEMS[idx % 10] + BRANCHES[idx % 12];
}

function ganZhiMonth(y, m, d) {
    var lichun = solarTermDay(y, 2);
    var cur = Math.floor(Date.UTC(y, m - 1, d) / 86400000);
    var gzY = cur < lichun.utcDayNum ? y - 1 : y;
    var mIdx = 0;
    for (var k = 0; k < 12; k++) {
        var termIndex = (k * 2 + 2) % 24;
        var ty = (termIndex < 2) ? gzY + 1 : gzY;
        var t = solarTermDay(ty, termIndex);
        if (cur >= t.utcDayNum) mIdx = k;
    }
    var yearStem = (gzY - 4) % 10;
    if (yearStem < 0) yearStem += 10;
    var firstMonthStem = ((yearStem % 5) * 2 + 2) % 10;
    var stem = STEMS[(firstMonthStem + mIdx) % 10];
    var branch = BRANCHES[(mIdx + 2) % 12];
    return stem + branch + "月";
}

function solarToLunar(y, m, d) {
    var offset = Math.floor((Date.UTC(y, m - 1, d) - Date.UTC(1900, 0, 31)) / 86400000);
    if (y < 1900 || y > 2100 || offset < 0) {
        return {
            solarYear: y, solarMonth: m, solarDay: d,
            lunarYear: y, lunarMonth: 0, lunarDay: 0, isLeap: false,
            monthCn: "", dayCn: "", fullLunarCn: "--", gzYear: "", gzMonth: "", zodiac: "",
            term: "", festival: "", cellLabel: "", isHighlight: false,
            nextTerm: { name: "", days: 0 },
            weekdayCn: WEEKDAYS[new Date(y, m - 1, d).getDay()]
        };
    }

    var i, temp = 0;
    for (i = 1900; i < 2101 && offset > 0; i++) {
        temp = lunarYearDays(i);
        offset -= temp;
    }
    if (offset < 0) {
        offset += temp;
        i--;
    }

    var lunarYear = i;
    var leap = leapMonth(lunarYear);
    var isLeap = false;

    for (i = 1; i < 13 && offset > 0; i++) {
        if (leap > 0 && i === (leap + 1) && !isLeap) {
            --i;
            isLeap = true;
            temp = leapDays(lunarYear);
        } else {
            temp = monthDays(lunarYear, i);
        }
        if (isLeap && i === (leap + 1)) isLeap = false;
        offset -= temp;
    }

    if (offset === 0 && leap > 0 && i === leap + 1) {
        if (isLeap) {
            isLeap = false;
        } else {
            isLeap = true;
            --i;
        }
    }
    if (offset < 0) {
        offset += temp;
        --i;
    }

    var lunarMonth = i;
    var lunarDay = offset + 1;

    var monthCn = (isLeap ? "闰" : "") + LUNAR_MONTHS[lunarMonth - 1] + "月";
    var dayCn = LUNAR_DAYS[lunarDay] || "";
    var gzY = ganZhiYear(lunarYear);
    var zodiac = ZODIAC[(lunarYear - 4) % 12];
    var gzM = ganZhiMonth(y, m, d);
    var term = getSolarTerm(y, m, d);
    var nextTerm = getNextSolarTerm(y, m, d);

    var festival = "";
    if (!isLeap) {
        var lKey = lunarMonth + "-" + lunarDay;
        if (LUNAR_FESTIVALS[lKey]) festival = LUNAR_FESTIVALS[lKey];
        if (lunarMonth === 12 && lunarDay === monthDays(lunarYear, 12)) {
            festival = "除夕";
        }
    }
    if (!festival) {
        var sKey = m + "-" + d;
        if (SOLAR_FESTIVALS[sKey]) festival = SOLAR_FESTIVALS[sKey];
    }

    var cellLabel = festival || term || (lunarDay === 1 ? monthCn : dayCn);
    var isHighlight = !!(festival || term);
    var wd = new Date(y, m - 1, d).getDay();

    return {
        solarYear: y,
        solarMonth: m,
        solarDay: d,
        lunarYear: lunarYear,
        lunarMonth: lunarMonth,
        lunarDay: lunarDay,
        isLeap: isLeap,
        monthCn: monthCn,
        dayCn: dayCn,
        fullLunarCn: monthCn + dayCn,
        gzYear: gzY,
        gzMonth: gzM,
        zodiac: zodiac,
        term: term,
        festival: festival,
        cellLabel: cellLabel,
        isHighlight: isHighlight,
        nextTerm: nextTerm,
        weekdayCn: WEEKDAYS[wd]
    };
}

function buildMonthGrid(y, m) {
    var firstDay = new Date(y, m - 1, 1);
    var firstWd = (firstDay.getDay() + 6) % 7;
    var daysInMonth = new Date(y, m, 0).getDate();
    var totalCells = (firstWd + daysInMonth) > 35 ? 42 : 35;

    var prevY = m === 1 ? y - 1 : y;
    var prevM = m === 1 ? 12 : m - 1;
    var prevDays = new Date(prevY, prevM, 0).getDate();
    var nextY = m === 12 ? y + 1 : y;
    var nextM = m === 12 ? 1 : m + 1;

    var cells = [];
    for (var i = 0; i < totalCells; i++) {
        var cy, cm, cd, inMonth;
        if (i < firstWd) {
            cy = prevY; cm = prevM; cd = prevDays - firstWd + i + 1; inMonth = false;
        } else if (i < firstWd + daysInMonth) {
            cy = y; cm = m; cd = i - firstWd + 1; inMonth = true;
        } else {
            cy = nextY; cm = nextM; cd = i - firstWd - daysInMonth + 1; inMonth = false;
        }
        var info = solarToLunar(cy, cm, cd);
        info.inMonth = inMonth;
        info.isWeekend = (i % 7 >= 5);
        cells.push(info);
    }
    return cells;
}
