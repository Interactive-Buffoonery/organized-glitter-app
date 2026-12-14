const { contextBridge, ipcRenderer } = require('electron');

if (process.isMainFrame) {
  contextBridge.exposeInMainWorld('organizedGlitter', { desktop: true });
  document.addEventListener(
    'click',
    async event => {
      const input = event.target;
      if (
        !(input instanceof HTMLInputElement) ||
        input.type !== 'file' ||
        !input.hasAttribute('data-photo-source') ||
        input.multiple ||
        input.disabled ||
        event.defaultPrevented ||
        !navigator.userActivation.isActive
      )
        return;
      event.preventDefault();
      const photo = await ipcRenderer.invoke('choose-photo');
      if (!photo || !input.isConnected || input.disabled || input.type !== 'file') return;
      const transfer = new DataTransfer();
      transfer.items.add(new File([photo.bytes], photo.name, { type: photo.type }));
      input.files = transfer.files;
      input.dispatchEvent(new Event('change', { bubbles: true }));
    },
    true
  );
}
