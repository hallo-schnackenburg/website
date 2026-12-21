// 404 page: an entry that was renamed or moved has a new address. The old one still ends with the last six characters of its id (looked up in addresses.json).
const missing = document.querySelector('[data-missing]')
const tail = location.pathname.replace(/\/+$/, '').match(/-([0-9a-z]{6})$/)?.[1]

if (tail) {
  missing.hidden = true
  fetch('/addresses.json')
    .then((response) => response.json())
    .then((addresses) => {
      const id = Object.keys(addresses).find((key) => key.endsWith(tail))
      if (id && addresses[id] !== location.pathname) location.replace(addresses[id] + location.search + location.hash)
      else missing.hidden = false
    })
    .catch(() => { missing.hidden = false })
}
