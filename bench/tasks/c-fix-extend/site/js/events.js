(function () {
  var EVENTS = [
    { date: '2027-01-16', time: '6:00pm', title: 'Acoustic evening with The Wattle Duo', type: 'Live music' },
    { date: '2027-01-28', time: '5:30pm', title: 'Latte art for beginners', type: 'Workshop' },
    { date: '2027-02-13', time: '6:30pm', title: 'Valentine\'s jazz night', type: 'Live music' },
    { date: '2027-02-24', time: '5:30pm', title: 'Sourdough basics', type: 'Workshop' },
    { date: '2027-03-20', time: '6:00pm', title: 'Folk night with Ruby Hale', type: 'Live music' },
    { date: '2027-04-10', time: '10:00am', title: 'Coffee cupping morning', type: 'Workshop' }
  ];

  var DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
  var MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  function pad(n) { return (n < 10 ? '0' : '') + n; }

  function todayIso() {
    var t = new Date();
    return t.getFullYear() + '-' + pad(t.getMonth() + 1) + '-' + pad(t.getDate());
  }

  function formatDate(iso) {
    var parts = iso.split('-').map(Number);
    var d = new Date(parts[0], parts[1] - 1, parts[2]);
    return DAYS[d.getDay()] + ' ' + d.getDate() + ' ' + MONTHS[d.getMonth() + 1] + ' ' + d.getFullYear();
  }

  var list = document.getElementById('event-list');
  var today = todayIso();
  var upcoming = EVENTS
    .filter(function (ev) { return ev.date >= today; })
    .sort(function (a, b) { return a.date < b.date ? -1 : a.date > b.date ? 1 : 0; });

  if (upcoming.length === 0) {
    var none = document.createElement('li');
    none.textContent = 'No upcoming events right now – check back soon.';
    list.appendChild(none);
    return;
  }

  upcoming.forEach(function (ev) {
    var li = document.createElement('li');
    li.className = 'event';
    var h = document.createElement('h2');
    h.textContent = ev.title;
    var when = document.createElement('p');
    when.className = 'when';
    when.textContent = formatDate(ev.date) + ' · ' + ev.time;
    var type = document.createElement('span');
    type.className = 'type';
    type.textContent = ev.type;
    li.appendChild(h);
    li.appendChild(when);
    li.appendChild(type);
    list.appendChild(li);
  });
})();
