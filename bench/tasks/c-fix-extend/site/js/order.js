(function () {
  var form = document.getElementById('order-builder');
  var totalEl = document.getElementById('order-total');
  var inputs = form.querySelectorAll('input[data-price]');

  function money(n) {
    return '$' + n.toFixed(2);
  }

  function update() {
    var total = 0;
    inputs.forEach(function (input) {
      var qty = Math.max(0, parseInt(input.value, 10) || 0);
      var price = parseInt(input.dataset.price, 10);
      total += qty * price;
    });
    totalEl.textContent = money(total);
  }

  form.addEventListener('input', update);
  form.addEventListener('submit', function (e) { e.preventDefault(); });
  update();
})();
