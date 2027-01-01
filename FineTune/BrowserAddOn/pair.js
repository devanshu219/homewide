const api = globalThis.browser ?? globalThis.chrome;
document.querySelector('form').addEventListener('submit', async (event) => {
  event.preventDefault();
  const field = document.querySelector('#code');
  await api.storage.local.set({ code: field.value.trim() });
  field.value = '';
  document.querySelector('[role=status]').textContent = 'Saved. Play something in a tab: Homewide’s settings then show this browser as connected.';
});
