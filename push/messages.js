self.addEventListener('push', event => {
  if (!event.data) return;
  const message = event.data.json().notification;
  if (message) event.waitUntil(self.registration.showNotification(message.title || 'Maekel', { body: message.body }));
});
self.addEventListener('notificationclick', event => {
  event.notification.close();
  event.waitUntil(clients.openWindow(new URL('../', self.location.href).href));
});
