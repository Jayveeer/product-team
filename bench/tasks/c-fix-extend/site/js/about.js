(function () {
  var TEAM = [
    { name: 'Hannah Moore', role: 'Owner and head baker', bio: 'Hannah trained as a pastry chef in Melbourne before moving to Castlemaine to open Little Fern.' },
    { name: 'Sam Moore', role: 'Owner and barista', bio: 'Sam looks after the coffee, the roaster relationships and the music nights.' },
    { name: 'Jess Tran', role: 'Kitchen lead', bio: 'Jess runs the kitchen and is the reason the soup of the day is always worth ordering.' }
  ];

  var list = document.getElementById('team-list');
  TEAM.forEach(function (person) {
    var li = document.createElement('li');
    var h = document.createElement('h3');
    h.textContent = person.name;
    var role = document.createElement('p');
    role.textContent = person.role;
    var bio = document.createElement('p');
    bio.textContent = person.bio;
    li.appendChild(h);
    li.appendChild(role);
    li.appendChild(bio);
    list.appendChild(li);
  });
})();
