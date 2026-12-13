(function () {
  var form = document.getElementById('contact-form');
  var status = document.getElementById('form-status');

  function setError(field, message) {
    var input = form.elements[field];
    var error = document.getElementById(field + '-error');
    error.textContent = message;
    if (message) {
      input.setAttribute('aria-invalid', 'true');
    } else {
      input.removeAttribute('aria-invalid');
    }
  }

  function validate(data) {
    var ok = true;
    setError('name', '');
    setError('email', '');
    setError('message', '');

    if (data.name.length < 2) {
      setError('name', 'Please enter your name.');
      ok = false;
    }
    if (data.email.length === 0) {
      setError('email', 'Please enter your email address so we can reply.');
      ok = false;
    }
    if (data.message.length < 10) {
      setError('message', 'Please write a message of at least 10 characters.');
      ok = false;
    }
    return ok;
  }

  form.addEventListener('submit', function (e) {
    e.preventDefault();
    var data = {
      name: form.elements.name.value.trim(),
      email: form.elements.email.value.trim(),
      message: form.elements.message.value.trim()
    };

    status.textContent = '';
    if (!validate(data)) {
      form.querySelector('[aria-invalid="true"]').focus();
      return;
    }

    status.textContent = 'Sending…';
    window.sendMessage(data).then(function () {
      status.innerHTML = 'Thanks, ' + data.name + '! We\'ll get back to you within two business days.';
      form.reset();
    });
  });
})();
