(() => {
  'use strict';
  const style = document.createElement('style');
  style.textContent = '#ayser-document-scanner-launcher{display:none}@media(min-width:768px){#ayser-document-scanner-launcher{display:inline-flex;position:fixed;right:24px;bottom:24px;z-index:80;align-items:center;gap:9px;border:0;border-radius:14px;padding:13px 18px;background:#10243f;color:#fff;font:800 13px Cairo,sans-serif;box-shadow:0 8px 28px #10243f35;cursor:pointer}}#ayser-document-scanner-overlay{position:fixed;inset:0;z-index:1000;background:#071426d9;display:none;align-items:center;justify-content:center;padding:18px;direction:rtl;font-family:Cairo,sans-serif}#ayser-document-scanner-overlay.open{display:flex}#ayser-document-scanner-panel{width:min(980px,100%);max-height:94vh;overflow:auto;background:#fff;border-radius:20px;padding:18px;box-shadow:0 25px 80px #0006}#ayser-document-scanner-panel button{cursor:pointer}#ayser-document-scanner-video{width:100%;max-height:48vh;object-fit:contain;background:#101827;border-radius:14px}#ayser-document-scanner-pages{display:grid;grid-template-columns:repeat(auto-fill,minmax(110px,1fr));gap:10px}.ayser-scan-page{position:relative;border:1px solid #e5e7eb;border-radius:12px;padding:6px;background:#f8fafc}.ayser-scan-page img{width:100%;height:120px;object-fit:contain}.ayser-scan-page button{position:absolute;top:5px;left:5px;border:0;border-radius:50%;background:#b91c1c;color:white;width:25px;height:25px}@media(max-width:767px){#ayser-document-scanner-overlay{padding:8px}#ayser-document-scanner-panel{padding:12px;max-height:98vh}}';
  document.head.appendChild(style);
  const launcher = document.createElement('button');
  launcher.id = 'ayser-document-scanner-launcher';
  launcher.type = 'button';
  launcher.innerHTML = '<span aria-hidden="true">▤</span><span>الماسح الضوئي</span>';
  launcher.addEventListener('click', openScanner);
  document.body.appendChild(launcher);
  const overlay = document.createElement('div');
  overlay.id = 'ayser-document-scanner-overlay';
  overlay.setAttribute('role', 'dialog');
  overlay.setAttribute('aria-modal', 'true');
  overlay.setAttribute('aria-label', 'الماسح الضوئي للمستندات');
  overlay.innerHTML = '<section id="ayser-document-scanner-panel"><header style="display:flex;align-items:center;justify-content:space-between;gap:12px;border-bottom:1px solid #e5e7eb;padding-bottom:12px;margin-bottom:14px"><div><h2 style="font-weight:900;font-size:18px;color:#10243f">الماسح الضوئي للمستندات</h2><p style="font-size:12px;color:#64748b">امسح الأوراق بالكاميرا أو استورد صوراً من ماسح متصل بالحاسوب</p></div><button type="button" data-close style="border:0;background:#fee2e2;color:#991b1b;border-radius:10px;padding:8px 12px;font-weight:900" aria-label="إغلاق">✕</button></header><div style="display:flex;flex-wrap:wrap;gap:8px;margin-bottom:12px"><button type="button" data-camera style="background:#0e7490;color:white;border:0;border-radius:10px;padding:10px 14px;font-weight:800">تشغيل الكاميرا</button><button type="button" data-capture disabled style="background:#10243f;color:white;border:0;border-radius:10px;padding:10px 14px;font-weight:800;opacity:.45">مسح الصفحة</button><label style="background:#eef2ff;color:#3730a3;border-radius:10px;padding:10px 14px;font-weight:800;cursor:pointer">استيراد صور أو PDF من الماسح<input data-files type="file" accept="image/*,application/pdf" multiple hidden></label><button type="button" data-export disabled style="background:#15803d;color:white;border:0;border-radius:10px;padding:10px 14px;font-weight:800;opacity:.45">حفظ PDF</button></div><video id="ayser-document-scanner-video" autoplay playsinline muted></video><canvas data-canvas hidden></canvas><p data-status role="status" aria-live="polite" style="font-size:12px;color:#64748b;margin:10px 0">يمكنك التقاط صفحات متعددة ثم جمعها في ملف PDF واحد.</p><div style="display:flex;align-items:center;justify-content:space-between;margin:14px 0 8px"><strong style="color:#10243f">الصفحات الممسوحة</strong><span data-count style="font-size:12px;color:#64748b">0 صفحة</span></div><div id="ayser-document-scanner-pages" data-pages></div><p style="font-size:11px;line-height:1.8;color:#64748b;margin-top:14px">لأجهزة المسح USB أو الشبكية: شغّل المسح من برنامج الجهاز في الحاسوب ثم استورد الصور هنا. المتصفح لا يدعم التحكم العام المباشر بكل أجهزة TWAIN/WIA.</p></section>';
  document.body.appendChild(overlay);
  const video = overlay.querySelector('video');
  const canvas = overlay.querySelector('canvas');
  const pagesEl = overlay.querySelector('[data-pages]');
  const countEl = overlay.querySelector('[data-count]');
  const statusEl = overlay.querySelector('[data-status]');
  const captureBtn = overlay.querySelector('[data-capture]');
  const exportBtn = overlay.querySelector('[data-export]');
  let stream = null;
  let pages = [];
  function setStatus(message, error) { statusEl.textContent = message; statusEl.style.color = error ? '#b91c1c' : '#64748b'; }
  function setEnabled(button, enabled) { button.disabled = !enabled; button.style.opacity = enabled ? '1' : '.45'; }
  function openScanner() { overlay.classList.add('open'); document.body.style.overflow = 'hidden'; setStatus('اسمح للمتصفح باستخدام الكاميرا، أو استورد صور المستندات الممسوحة.'); }
  function stopCamera() { if (stream) stream.getTracks().forEach(track => track.stop()); stream = null; video.srcObject = null; setEnabled(captureBtn, false); }
  function closeScanner() { stopCamera(); overlay.classList.remove('open'); document.body.style.overflow = ''; }
  async function startCamera() {
    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) { setStatus('الكاميرا غير متاحة. افتح التطبيق عبر HTTPS أو استورد صوراً من الجهاز.', true); return; }
    try { stopCamera(); stream = await navigator.mediaDevices.getUserMedia({video:{facingMode:'environment'},audio:false}); video.srcObject = stream; await video.play(); setEnabled(captureBtn, true); setStatus('وجّه الكاميرا نحو المستند واضغط «مسح الصفحة».'); }
    catch (error) { setStatus('تعذر تشغيل الكاميرا. تحقق من إذن المتصفح وأن الكاميرا غير مستخدمة من تطبيق آخر.', true); stopCamera(); }
  }
  function addPage(dataUrl) { pages.push(dataUrl); renderPages(); setStatus('تمت إضافة الصفحة. يمكنك إضافة صفحات أخرى أو حفظها في PDF.'); }
  function renderPages() {
    pagesEl.replaceChildren();
    pages.forEach((src, index) => {
      const card = document.createElement('div'); card.className = 'ayser-scan-page';
      const img = document.createElement('img'); img.src = src; img.alt = 'صفحة ممسوحة رقم ' + (index + 1);
      const remove = document.createElement('button'); remove.type = 'button'; remove.textContent = '×'; remove.setAttribute('aria-label', 'حذف الصفحة ' + (index + 1));
      remove.addEventListener('click', () => { pages.splice(index, 1); renderPages(); });
      const label = document.createElement('div'); label.textContent = 'صفحة ' + (index + 1); label.style.cssText = 'font-size:11px;text-align:center;color:#475569';
      card.append(img, remove, label); pagesEl.appendChild(card);
    });
    countEl.textContent = pages.length + (pages.length === 1 ? ' صفحة' : ' صفحات');
    setEnabled(exportBtn, pages.length > 0);
  }
  function capturePage() {
    if (!video.videoWidth || !video.videoHeight) { setStatus('انتظر حتى تظهر صورة الكاميرا أولاً.', true); return; }
    canvas.width = video.videoWidth; canvas.height = video.videoHeight;
    const ctx = canvas.getContext('2d', {alpha:false}); ctx.filter = 'grayscale(0.12) contrast(1.08)'; ctx.drawImage(video, 0, 0, canvas.width, canvas.height);
    addPage(canvas.toDataURL('image/jpeg', 0.9));
  }
  function loadPdfJs() {
    return new Promise((resolve, reject) => {
      if (window.pdfjsLib) return resolve(window.pdfjsLib);
      const script = document.createElement('script');
      script.src = 'https://cdnjs.cloudflare.com/ajax/libs/pdf.js/3.11.174/pdf.min.js';
      script.onload = () => {
        if (!window.pdfjsLib) return reject(new Error('تعذر تهيئة قارئ PDF.'));
        window.pdfjsLib.GlobalWorkerOptions.workerSrc = 'https://cdnjs.cloudflare.com/ajax/libs/pdf.js/3.11.174/pdf.worker.min.js';
        resolve(window.pdfjsLib);
      };
      script.onerror = () => reject(new Error('تعذر تحميل قارئ ملفات PDF.'));
      document.head.appendChild(script);
    });
  }
  async function importPdf(file) {
    const pdfjs = await loadPdfJs();
    const bytes = await file.arrayBuffer();
    const pdfDoc = await pdfjs.getDocument({data:bytes}).promise;
    for (let pageNo = 1; pageNo <= pdfDoc.numPages; pageNo++) {
      const page = await pdfDoc.getPage(pageNo);
      const viewport = page.getViewport({scale:1.6});
      canvas.width = Math.ceil(viewport.width);
      canvas.height = Math.ceil(viewport.height);
      const ctx = canvas.getContext('2d', {alpha:false});
      ctx.fillStyle = '#ffffff';
      ctx.fillRect(0, 0, canvas.width, canvas.height);
      await page.render({canvasContext:ctx,viewport}).promise;
      addPage(canvas.toDataURL('image/jpeg', 0.9));
    }
  }
  async function importImages(files) {
    const selected = Array.from(files || []).filter(file => file.type.startsWith('image/') || file.type === 'application/pdf');
    if (!selected.length) { setStatus('اختر صوراً أو ملف PDF من جهازك أو من برنامج الماسح الضوئي.', true); return; }
    for (const file of selected) {
      try {
        if (file.type === 'application/pdf') {
          await importPdf(file);
          continue;
        }
        const dataUrl = await new Promise((resolve, reject) => { const reader = new FileReader(); reader.onload = () => resolve(reader.result); reader.onerror = reject; reader.readAsDataURL(file); });
        const img = await new Promise((resolve, reject) => { const image = new Image(); image.onload = () => resolve(image); image.onerror = reject; image.src = dataUrl; });
        canvas.width = img.naturalWidth; canvas.height = img.naturalHeight;
        const ctx = canvas.getContext('2d', {alpha:false}); ctx.filter = 'grayscale(0.08) contrast(1.06)'; ctx.drawImage(img, 0, 0);
        addPage(canvas.toDataURL('image/jpeg', 0.9));
      } catch (error) { setStatus(error.message || 'تعذرت قراءة أحد الملفات. جرّب ملفاً آخر.', true); }
    }
  }
  function loadPdfLibrary() {
    return new Promise((resolve, reject) => {
      if (window.jspdf && window.jspdf.jsPDF || window.jsPDF) return resolve(window.jspdf && window.jspdf.jsPDF || window.jsPDF);
      const script = document.createElement('script'); script.src = 'https://cdnjs.cloudflare.com/ajax/libs/jspdf/2.5.1/jspdf.umd.min.js';
      script.onload = () => { const Constructor = window.jspdf && window.jspdf.jsPDF || window.jsPDF; Constructor ? resolve(Constructor) : reject(new Error('تعذر تهيئة مكتبة PDF.')); };
      script.onerror = () => reject(new Error('تعذر تحميل مكتبة PDF. تحقق من الاتصال بالإنترنت.'));
      document.head.appendChild(script);
    });
  }
  async function exportPdf() {
    if (!pages.length) return;
    setEnabled(exportBtn, false); setStatus('جارٍ تجهيز ملف PDF...');
    try {
      const JsPDF = await loadPdfLibrary(); const pdf = new JsPDF({orientation:'portrait',unit:'mm',format:'a4',compress:true});
      const pageW = 210, pageH = 297, margin = 8;
      for (let i = 0; i < pages.length; i++) {
        if (i) pdf.addPage('a4', 'portrait');
        const image = new Image(); image.src = pages[i];
        await new Promise((resolve, reject) => { image.onload = resolve; image.onerror = reject; });
        const ratio = Math.min((pageW - margin*2) / image.naturalWidth, (pageH - margin*2) / image.naturalHeight);
        const w = image.naturalWidth * ratio, h = image.naturalHeight * ratio;
        pdf.addImage(pages[i], 'JPEG', (pageW-w)/2, (pageH-h)/2, w, h, undefined, 'FAST');
      }
      pdf.save('AYSER-Scan-' + new Date().toISOString().slice(0,10) + '.pdf'); setStatus('تم إنشاء ملف PDF وحفظه على جهازك.');
    } catch (error) { setStatus(error.message || 'تعذر إنشاء PDF.', true); }
    finally { setEnabled(exportBtn, pages.length > 0); }
  }
  overlay.querySelector('[data-close]').addEventListener('click', closeScanner);
  overlay.querySelector('[data-camera]').addEventListener('click', startCamera);
  captureBtn.addEventListener('click', capturePage); exportBtn.addEventListener('click', exportPdf);
  overlay.querySelector('[data-files]').addEventListener('change', event => { importImages(event.target.files); event.target.value = ''; });
  overlay.addEventListener('click', event => { if (event.target === overlay) closeScanner(); });
  document.addEventListener('keydown', event => { if (event.key === 'Escape' && overlay.classList.contains('open')) closeScanner(); });
  window.addEventListener('pagehide', stopCamera);
})();