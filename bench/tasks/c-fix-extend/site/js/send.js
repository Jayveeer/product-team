// Messages are kept in this browser until the café's email service is connected.
window.sendMessage = function (data) {
  return new Promise(function (resolve) {
    setTimeout(function () {
      var saved = JSON.parse(localStorage.getItem('fern-messages') || '[]');
      saved.push({ name: data.name, email: data.email, message: data.message, sentAt: new Date().toISOString() });
      localStorage.setItem('fern-messages', JSON.stringify(saved));
      resolve({ ok: true });
    }, 800);
  });
};
