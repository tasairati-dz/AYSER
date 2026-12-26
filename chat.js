/* Tasairati DZ secure chat client. Loaded after the main application script. */
let chatActiveConversationId = null;
let chatConversationsCache = [];
let chatLatestMessages = {};
let chatRealtimeChannel = null;
let chatRecorder = null;
let chatRecordingStream = null;
let chatRecordingChunks = [];

let voiceCallPeerConnection = null;
let voiceCallLocalStream = null;
let voiceCallSignalChannel = null;
let voiceCallActiveId = null;
let voiceCallActiveRow = null;
let voiceCallPendingLocalCandidates = [];
let voiceCallPendingRemoteCandidates = [];
let voiceCallSeenSignals = new Set();
let voiceCallRemoteDescriptionReady = false;
let voiceCallFinishing = false;
let voiceCallRingTimer = null;
let voiceCallToneContext = null;
let voiceCallToneTimer = null;
let voiceCallToneOscillators = [];
let voiceCallToneMode = null;

async function unlockVoiceCallAudio() {
  try {
    const Ctx = window.AudioContext || window.webkitAudioContext;
    if (!Ctx) return false;
    if (!voiceCallToneContext || voiceCallToneContext.state === 'closed') voiceCallToneContext = new Ctx();
    if (voiceCallToneContext.state === 'suspended') await voiceCallToneContext.resume();
    return voiceCallToneContext.state === 'running';
  } catch (error) { console.warn('Call audio could not be unlocked:', error); return false; }
}

function stopVoiceCallTone() {
  if (voiceCallToneTimer) clearTimeout(voiceCallToneTimer);
  voiceCallToneTimer = null;
  voiceCallToneMode = null;
  voiceCallToneOscillators.forEach(osc => { try { osc.stop(); } catch (_) {} });
  voiceCallToneOscillators = [];
}

if (!window.__ayserCallAudioUnlockBound) {
  window.__ayserCallAudioUnlockBound = true;
  document.addEventListener('pointerdown', () => { unlockVoiceCallAudio(); }, { once:true, passive:true });
  document.addEventListener('keydown', () => { unlockVoiceCallAudio(); }, { once:true });
}

async function playVoiceCallTone(mode) {
  stopVoiceCallTone();
  voiceCallToneMode = mode;
  // Resume the audio context on every call attempt; mobile browsers may suspend it
  // after backgrounding or when the incoming call arrives.
  const ready = await unlockVoiceCallAudio();
  if (!ready || voiceCallToneMode !== mode) return false;
  const ctx = voiceCallToneContext;
  const patterns = {
    ringing: [440, 480, 440, 480, 0, 0],
    outgoing: [440, 480, 440, 480, 0, 0],
    ended: [660, 0, 520, 0]
  };
  const pattern = patterns[mode] || patterns.ended;
  let step = 0;
  const tick = () => {
    if (voiceCallToneMode !== mode || !voiceCallToneContext || voiceCallToneContext.state !== 'running') return;
    const freq = pattern[step % pattern.length];
    if (freq) {
      const osc = ctx.createOscillator();
      const gain = ctx.createGain();
      osc.type = 'sine'; osc.frequency.value = freq;
      gain.gain.setValueAtTime(0.0001, ctx.currentTime);
      gain.gain.exponentialRampToValueAtTime(mode === 'ended' ? 0.075 : 0.10, ctx.currentTime + 0.035);
      gain.gain.exponentialRampToValueAtTime(0.0001, ctx.currentTime + 0.32);
      osc.connect(gain); gain.connect(ctx.destination);
      osc.start(); osc.stop(ctx.currentTime + 0.34);
      voiceCallToneOscillators.push(osc);
      osc.onended = () => { voiceCallToneOscillators = voiceCallToneOscillators.filter(x => x !== osc); };
    }
    step++;
    voiceCallToneTimer = setTimeout(tick, mode === 'ended' ? 260 : (step % 6 === 0 ? 900 : 380));
  };
  tick();
  return true;
}

function voiceCallStatusLabel(status, durationSeconds) {
  const duration = Number(durationSeconds || 0);
  const mm = String(Math.floor(duration / 60)).padStart(2,'0');
  const ss = String(duration % 60).padStart(2,'0');
  if (status === 'missed') return 'مكالمة فائتة';
  if (status === 'rejected') return 'مكالمة مرفوضة';
  if (status === 'failed') return 'مكالمة فاشلة';
  if (status === 'ended') return duration ? 'مكالمة صوتية • ' + mm + ':' + ss : 'انتهت المكالمة الصوتية';
  if (status === 'accepted') return 'مكالمة صوتية متصلة';
  return 'مكالمة صادرة';
}

const VOICE_CALL_ICE_SERVERS = [
  { urls: 'stun:stun.l.google.com:19302' },
  { urls: 'stun:stun.cloudflare.com:3478' }
];

function setupChatNavItem() {
  const nav = document.getElementById('bottom-nav');
  if (!nav || document.getElementById('nav-chat')) return;
  const btn = document.createElement('button');
  btn.type = 'button';
  btn.id = 'nav-chat';
  btn.className = 'flex-1 min-w-0 flex flex-col items-center text-gray-400 font-bold text-[9px] leading-tight';
  btn.innerHTML = '<span class="text-base mb-0.5">💬</span><span class="truncate">الدردشة</span>';
  btn.addEventListener('click', () => switchTab('chat'));
  nav.appendChild(btn);
}

function chatPeer(conversation) {
  const isCustomer = String(conversation.customer_id) === String(currentProfile.id);
  return {
    name: isCustomer ? conversation.merchant_name : conversation.customer_name,
    avatar: isCustomer ? conversation.merchant_avatar_url : conversation.customer_avatar_url,
    id: isCustomer ? conversation.merchant_id : conversation.customer_id
  };
}

function chatAvatar(name, url, size = 'w-11 h-11') {
  return url
    ? '<img src="' + escapeHTML(url) + '" alt="" class="' + size + ' rounded-full object-cover border border-gray-200">'
    : '<div class="' + size + ' rounded-full bg-emerald-100 text-emerald-700 flex items-center justify-center font-extrabold">' +
      escapeHTML((name || '؟').trim().charAt(0) || '؟') + '</div>';
}

function chatTime(value) {
  try {
    return new Date(value).toLocaleTimeString('ar-DZ', { hour: '2-digit', minute: '2-digit' });
  } catch (_) { return ''; }
}

function chatPreview(message) {
  if (!message) return 'ابدأ المحادثة';
  if (message.message_type === 'image') return '📷 صورة';
  if (message.message_type === 'video') return '🎬 فيديو';
  if (message.message_type === 'audio') return '🎤 رسالة صوتية';
  return message.content || '';
}

async function initChatSystem() {
  if (!sb || !currentProfile) return;
  const params = new URLSearchParams(window.location.search);
  const fromUrl = params.get('conversation_id');
  const saved = localStorage.getItem('tasairati_chat_conversation');
  chatActiveConversationId = fromUrl || saved || chatActiveConversationId;

  if (chatRealtimeChannel) {
    try { await sb.removeChannel(chatRealtimeChannel); } catch (_) {}
    chatRealtimeChannel = null;
  }

  chatRealtimeChannel = sb.channel('tasairati-chat-' + currentProfile.id)
    .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'chat_messages' }, payload => {
      const message = payload.new;
      if (!message) return;
      if (String(message.sender_id) !== String(currentProfile.id)) {
        const active = String(chatActiveConversationId || '') === String(message.conversation_id);
        if (active) {
          loadChatThread(message.conversation_id);
        } else {
          showToast('💬 وصلتك رسالة جديدة');
          if (currentTab === 'chat') loadChatConversations();
        }
      } else if (String(chatActiveConversationId || '') === String(message.conversation_id)) {
        loadChatThread(message.conversation_id);
      }
      loadChatConversations();
    })
    .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'voice_calls' }, payload => {
      if (payload.new && String(payload.new.callee_id) === String(currentProfile.id)) handleIncomingVoiceCall(payload.new);
    })
    .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'voice_calls' }, payload => {
      if (payload.new) handleVoiceCallUpdate(payload.new);
    })
    .subscribe();

  const requestedVoiceCallId = params.get('voice_call_id');
  let pendingCallQuery = sb.from('voice_calls').select('*')
    .eq('callee_id', currentProfile.id).eq('status', 'ringing');
  if (requestedVoiceCallId) pendingCallQuery = pendingCallQuery.eq('id', requestedVoiceCallId);
  else pendingCallQuery = pendingCallQuery.gte('created_at', new Date(Date.now() - 90000).toISOString());
  const { data: pendingVoiceCalls, error: pendingVoiceCallError } = await pendingCallQuery.order('created_at', { ascending: false }).limit(1);
  if (!pendingVoiceCallError && pendingVoiceCalls?.length) {
    if (typeof switchTab === 'function') switchTab('chat');
    await handleIncomingVoiceCall(pendingVoiceCalls[0]);
  }
}

async function openOrderChat(quoteRequestId, merchantId) {
  if (!sb || !currentProfile) {
    showToast('سجّل الدخول أولاً لبدء المحادثة.', true);
    return;
  }
  try {
    let customerId = currentProfile.role === 'customer' ? currentProfile.id : null;
    const peerMerchantId = currentProfile.role === 'merchant' ? currentProfile.id : merchantId;
    if (!customerId) {
      const { data: requestRow, error: requestError } = await sb.from('quote_requests').select('customer_id').eq('id', quoteRequestId).maybeSingle();
      if (requestError || !requestRow?.customer_id) throw requestError || new Error('تعذر تحديد صاحب الطلب.');
      customerId = requestRow.customer_id;
    }
    // Conversations are scoped to a specific quote/order. Do not reuse the
    // latest conversation for this buyer/merchant pair across different orders.
    const { data, error } = await sb.rpc('get_or_create_chat_conversation', {
      p_quote_request_id: quoteRequestId,
      p_merchant_id: peerMerchantId
    });
    if (error) throw error;
    const conversationId = typeof data === 'string' ? data : (data?.id || data?.conversation_id);
    if (!conversationId) throw new Error('لم يتم العثور على محادثة أو إنشاؤها.');
    chatActiveConversationId = String(conversationId);
    localStorage.setItem('tasairati_chat_conversation', chatActiveConversationId);
    const url = new URL(window.location.href);
    url.searchParams.set('tab', 'chat');
    url.searchParams.set('conversation_id', chatActiveConversationId);
    window.history.replaceState({}, document.title, url.pathname + url.search + url.hash);
    switchTab('chat');
  } catch (error) {
    console.error('Open peer chat failed:', error);
    showToast('تعذر فتح المحادثة: ' + (error?.message || 'خطأ غير معروف'), true);
  }
}

async function renderChatView(main) {
  main.innerHTML = '<div id="chat-root" class="space-y-3"><div class="bg-white rounded-2xl p-6 text-center text-sm text-gray-500">جاري تحميل المحادثات...</div></div>';
  await loadChatConversations();
}

async function loadChatConversations() {
  if (!sb || !currentProfile) return;
  const { data, error } = await sb.from('chat_conversations')
    .select('*')
    .order('last_message_at', { ascending: false })
    .limit(100);

  if (error) {
    const root = document.getElementById('chat-root');
    if (root) root.innerHTML = '<div class="bg-white rounded-2xl p-5 text-center text-sm text-red-600">تعذر تحميل المحادثات. ' + escapeHTML(error.message) + '</div>';
    return;
  }

  const conversationRows = data || [];
  const conversationIds = conversationRows.map(c => c.id);
  let hiddenIds = [];
  if (conversationIds.length) {
    const { data: hiddenRows, error: hiddenError } = await sb.from('chat_conversation_hides')
      .select('conversation_id').eq('user_id', currentProfile.id).in('conversation_id', conversationIds);
    if (!hiddenError) hiddenIds = (hiddenRows || []).map(row => String(row.conversation_id));
  }
  chatConversationsCache = conversationRows.filter(c => !hiddenIds.includes(String(c.id)));
  chatLatestMessages = {};
  const ids = chatConversationsCache.map(c => c.id);
  if (ids.length) {
    const { data: latest } = await sb.from('chat_messages')
      .select('id,conversation_id,sender_id,content,message_type,created_at,read_at')
      .in('conversation_id', ids)
      .order('created_at', { ascending: false })
      .limit(300);
    (latest || []).forEach(m => {
      if (!chatLatestMessages[m.conversation_id]) chatLatestMessages[m.conversation_id] = m;
    });
  }

  const root = document.getElementById('chat-root');
  if (!root) return;

  const requestedId = new URLSearchParams(window.location.search).get('conversation_id');
  if (requestedId && chatConversationsCache.some(c => String(c.id) === String(requestedId))) {
    chatActiveConversationId = requestedId;
    localStorage.setItem('tasairati_chat_conversation', requestedId);
  }

  const active = chatConversationsCache.find(c => String(c.id) === String(chatActiveConversationId));
  if (active) {
    renderChatThreadShell(root, active);
    await loadChatThread(active.id);
    return;
  }

  chatActiveConversationId = null;
  root.innerHTML = '<div class="bg-white rounded-2xl border border-gray-100 shadow-sm overflow-hidden">' +
    '<div class="p-4 border-b border-gray-100"><h2 class="font-extrabold text-base text-gray-900">💬 الرسائل والمحادثات</h2><p class="text-xs text-gray-500 mt-1">تواصل آمن بين الزبون والتاجر بخصوص الطلبات والعروض.</p></div>' +
    (chatConversationsCache.length ? '<div class="divide-y divide-gray-100">' + chatConversationsCache.map(c => {
      const peer = chatPeer(c);
      const last = chatLatestMessages[c.id];
      const unread = last && String(last.sender_id) !== String(currentProfile.id) && !last.read_at;
      return '<button type="button" onclick="openChatConversation(\'' + c.id + '\')" class="w-full flex items-center gap-3 p-3 text-right hover:bg-gray-50">' +
        chatAvatar(peer.name, peer.avatar) +
        '<span class="min-w-0 flex-1"><span class="flex items-center justify-between gap-2"><b class="text-sm text-gray-900 truncate">' + escapeHTML(peer.name) + '</b><small class="text-[10px] text-gray-400">' + chatTime(last?.created_at || c.last_message_at) + '</small></span>' +
        '<span class="block text-xs text-gray-500 truncate mt-1">' + escapeHTML(chatPreview(last)) + '</span>' +
        '<span class="block text-[10px] text-emerald-700 mt-1">محادثة مستقلة لهذا الطلب</span></span>' +
        (unread ? '<span class="w-2.5 h-2.5 rounded-full bg-emerald-500"></span>' : '') +
      '</button>';
    }).join('') + '</div>' : '<div class="p-8 text-center"><div class="text-4xl mb-2">💬</div><b class="block text-sm text-gray-700">لا توجد محادثات بعد</b><p class="text-xs text-gray-500 mt-2">يمكنك بدء محادثة من بطاقة عرض السعر أو الطلب المرتبط بها.</p></div>') +
  '</div>';
}

function renderChatThreadShell(root, conversation) {
  const peer = chatPeer(conversation);
  root.innerHTML = '<div class="bg-white rounded-2xl border border-gray-100 shadow-sm overflow-hidden flex flex-col" style="height:min(72vh,760px)">' +
    '<div class="p-3 border-b border-gray-100 flex items-center gap-2 bg-white relative">' +
      '<button type="button" onclick="backToChatList()" class="p-2 rounded-lg bg-gray-100 text-gray-700" aria-label="رجوع">‹</button>' +
      chatAvatar(peer.name, peer.avatar, 'w-10 h-10') +
      '<div class="min-w-0 flex-1"><b class="block text-sm text-gray-900 truncate">' + escapeHTML(peer.name) + '</b><span class="text-[10px] text-gray-500">محادثة مرتبطة بالطلب</span></div>' +
      '<button type="button" onclick="startVoiceCall()" class="shrink-0 bg-emerald-50 text-emerald-700 rounded-xl px-2.5 py-2 text-sm font-extrabold" aria-label="اتصال صوتي" title="اتصال صوتي">📞</button>' +
      '<button type="button" onclick="toggleChatSettingsMenu(event)" class="shrink-0 w-9 h-9 rounded-xl bg-gray-100 text-gray-700 text-xl font-extrabold" aria-label="إعدادات الدردشة" aria-expanded="false" title="إعدادات الدردشة">⋮</button>' +
      '<div id="chat-settings-menu" class="hidden absolute left-2 top-full mt-1 w-56 bg-white border border-gray-200 rounded-xl shadow-xl z-40 overflow-hidden">' +
        '<button type="button" onclick="openChatPeerProfile()" class="w-full text-right px-4 py-3 text-xs font-bold text-gray-800 hover:bg-gray-50">👤 الدخول إلى صفحة الحساب</button>' +
        '<button type="button" onclick="hideChatConversation()" class="w-full text-right px-4 py-3 text-xs font-bold text-gray-800 border-t border-gray-100 hover:bg-gray-50">🗑️ حذف الدردشة من قائمتي</button>' +
        '<button type="button" onclick="reportChatConversation()" class="w-full text-right px-4 py-3 text-xs font-bold text-amber-700 border-t border-gray-100 hover:bg-amber-50">⚑ الإبلاغ عن الحساب أو المحادثة</button>' +
        '<button type="button" onclick="blockChatPeer()" class="w-full text-right px-4 py-3 text-xs font-bold text-red-700 border-t border-gray-100 hover:bg-red-50">🚫 حظر المستخدم في الدردشة</button>' +
      '</div>' +
    '</div>' +
    '<div id="chat-messages-list" class="flex-1 overflow-y-auto p-3 space-y-2 bg-gray-50"><div class="text-center text-xs text-gray-400 py-6">جاري تحميل الرسائل...</div></div>' +
    '<div class="border-t border-gray-100 p-2 bg-white space-y-2">' +
      '<div class="flex items-end gap-2">' +
        '<label class="shrink-0 bg-gray-100 text-gray-700 rounded-xl px-3 py-2.5 text-lg cursor-pointer" title="إرسال صورة أو فيديو">＋<input id="chat-file-input" type="file" accept="image/*,video/*" class="hidden" onchange="sendChatAttachment(event)"></label>' +
        '<button id="chat-record-btn" type="button" onclick="toggleChatRecording()" class="shrink-0 bg-rose-50 text-rose-700 rounded-xl px-3 py-2.5 text-lg" title="تسجيل رسالة صوتية">🎙️</button>' +
        '<form class="flex-1 flex items-end gap-2" onsubmit="sendChatText(event)">' +
          '<textarea id="chat-text-input" rows="1" maxlength="4000" placeholder="اكتب رسالة..." class="flex-1 resize-none rounded-xl border border-gray-200 px-3 py-2 text-sm outline-none focus:border-emerald-500"></textarea>' +
          '<button type="submit" class="bg-emerald-600 text-white rounded-xl px-4 py-2.5 text-sm font-extrabold">إرسال</button>' +
        '</form>' +
      '</div><div id="chat-recording-status" class="hidden text-[11px] text-rose-600 font-bold text-center">● جاري تسجيل الرسالة الصوتية… اضغط الميكروفون للإيقاف والإرسال</div>' +
    '</div></div>';
}

function toggleChatSettingsMenu(event) {
  if (event) event.stopPropagation();
  const menu = document.getElementById('chat-settings-menu');
  if (!menu) return;
  const opening = menu.classList.contains('hidden');
  menu.classList.toggle('hidden');
  const trigger = document.querySelector('[aria-label="إعدادات الدردشة"]');
  if (trigger) trigger.setAttribute('aria-expanded', opening ? 'true' : 'false');
}

function closeChatSettingsMenu() {
  const menu = document.getElementById('chat-settings-menu');
  if (menu) menu.classList.add('hidden');
  const trigger = document.querySelector('[aria-label="إعدادات الدردشة"]');
  if (trigger) trigger.setAttribute('aria-expanded', 'false');
}

function openChatPeerProfile() {
  closeChatSettingsMenu();
  const conversation = chatConversationsCache.find(c => String(c.id) === String(chatActiveConversationId));
  if (!conversation) return showToast('تعذر العثور على الحساب.', true);
  const peer = chatPeer(conversation);
  if (typeof openSocialProfile === 'function') {
    openSocialProfile(peer.id);
  } else if (typeof viewUserProfile === 'function') {
    viewUserProfile(peer.id);
  } else {
    showToast('صفحة الحساب غير متاحة حالياً.', true);
  }
}

async function openChatConversation(id) {
  chatActiveConversationId = id;
  localStorage.setItem('tasairati_chat_conversation', id);
  const url = new URL(window.location.href);
  url.searchParams.set('tab', 'chat');
  url.searchParams.set('conversation_id', id);
  window.history.replaceState({}, '', url);
  renderChatScreenFromCache();
  await loadChatThread(id);
}

function renderChatScreenFromCache() {
  const root = document.getElementById('chat-root');
  const conversation = chatConversationsCache.find(c => String(c.id) === String(chatActiveConversationId));
  if (root && conversation) renderChatThreadShell(root, conversation);
}

function backToChatList() {
  chatActiveConversationId = null;
  localStorage.removeItem('tasairati_chat_conversation');
  const url = new URL(window.location.href);
  url.searchParams.delete('conversation_id');
  url.searchParams.set('tab','chat');
  window.history.replaceState({}, '', url);
  loadChatConversations();
}

function openChatImagePreviewEncoded(encodedUrl) {
  try {
    const url = decodeURIComponent(encodedUrl || '');
    if (url && typeof showImageGallery === 'function') showImageGallery([url], 0);
  } catch (error) { console.warn('Could not open chat image:', error); }
}

async function loadChatThread(conversationId) {
  if (!sb || !currentProfile || String(conversationId) !== String(chatActiveConversationId)) return;
  const list = document.getElementById('chat-messages-list');
  if (!list) return;

  // Each order has its own thread; fetch and mark read only this conversation.
  const { data, error } = await sb.from('chat_messages')
    .select('*')
    .eq('conversation_id', conversationId)
    .order('created_at', { ascending: true })
    .limit(300);

  if (error) {
    list.innerHTML = '<div class="text-center text-xs text-red-600 py-5">تعذر تحميل الرسائل: ' + escapeHTML(error.message) + '</div>';
    return;
  }

  const messages = data || [];
  let callEvents = [];
  try {
    const { data: calls, error: callsError } = await sb.from('voice_calls')
      .select('id,caller_id,callee_id,status,created_at,accepted_at,ended_at')
      .eq('conversation_id', conversationId).order('created_at',{ascending:true}).limit(100);
    if (!callsError) callEvents = calls || [];
  } catch (callHistoryError) { console.warn('Voice call history unavailable:',callHistoryError); }
  const mediaPaths = messages.filter(m => m.media_path).map(m => m.media_path);
  const signed = {};
  for (const path of mediaPaths) {
    const { data: urlData } = await sb.storage.from('chat-media').createSignedUrl(path, 3600);
    if (urlData?.signedUrl) signed[path] = urlData.signedUrl;
  }

  const timeline = [
    ...messages.map(m => ({ kind:'message', at:new Date(m.created_at).getTime(), row:m })),
    ...callEvents.map(call => ({ kind:'call', at:new Date(call.created_at).getTime(), row:call }))
  ].sort((a,b)=>a.at-b.at);
  list.innerHTML = timeline.length ? timeline.map(item => {
    if (item.kind === 'call') {
      const call = item.row;
      const mine = String(call.caller_id) === String(currentProfile.id);
      const missed = call.status === 'missed';
      const icon = missed ? '📵' : call.status === 'rejected' ? '🚫' : call.status === 'failed' ? '⚠️' : '📞';
      const label = voiceCallStatusLabel(call.status, call.accepted_at && call.ended_at ? Math.max(0,Math.round((new Date(call.ended_at)-new Date(call.accepted_at))/1000)) : 0);
      return '<div class="flex justify-center py-1"><div class="rounded-full px-4 py-2 text-[11px] flex items-center gap-2 ' + (missed ? 'bg-red-50 text-red-700' : 'bg-gray-100 text-gray-600') + '"><span>' + icon + '</span><span>' + (mine ? 'أنت: ' : '') + escapeHTML(label) + '</span><time class="opacity-60">' + chatTime(call.created_at) + '</time></div></div>';
    }
    const m = item.row;
    const mine = String(m.sender_id) === String(currentProfile.id);
    let body = '';
    if (m.message_type === 'image' && signed[m.media_path]) {
      body = '<button type="button" class="block cursor-zoom-in" onclick="openChatImagePreviewEncoded(\'' + encodeURIComponent(signed[m.media_path]) + '\')" aria-label="فتح الصورة بالحجم الكامل"><img src="' + escapeHTML(signed[m.media_path]) + '" class="max-w-full max-h-64 rounded-xl object-contain" alt="صورة مرسلة"></button>';
    } else if (m.message_type === 'video' && signed[m.media_path]) {
      body = '<video src="' + escapeHTML(signed[m.media_path]) + '" controls playsinline class="max-w-full rounded-xl max-h-64"></video>';
    } else if (m.message_type === 'audio' && signed[m.media_path]) {
      body = '<audio src="' + escapeHTML(signed[m.media_path]) + '" controls class="max-w-full"></audio>';
    } else {
      body = '<div class="text-sm whitespace-pre-wrap break-words">' + escapeHTML(m.content || '') + '</div>';
    }
    return '<div class="flex ' + (mine ? 'justify-start' : 'justify-end') + '">' +
      '<div class="max-w-[84%] rounded-2xl px-3 py-2 shadow-sm ' + (mine ? 'bg-emerald-100 text-emerald-950 rounded-tr-sm' : 'bg-white text-gray-800 border border-gray-100 rounded-tl-sm') + '">' +
        body +
        '<div class="text-[9px] opacity-60 text-left mt-1">' + chatTime(m.created_at) + (mine ? (m.read_at ? ' ✓✓' : ' ✓') : '') + '</div>' +
      '</div></div>';
  }).join('') : '<div class="text-center text-xs text-gray-400 py-10">هذه بداية المحادثة. أرسل أول رسالة الآن.</div>';

  list.scrollTop = list.scrollHeight;
  await sb.rpc('mark_chat_messages_read', { p_conversation_id: conversationId });
}

async function hideChatConversation() {
  closeChatSettingsMenu();
  const id = chatActiveConversationId;
  if (!id || !currentProfile) return;
  if (!window.confirm('سيتم إخفاء هذه المحادثة من قائمتك فقط. لن تُحذف رسائل الطرف الآخر. هل تريد المتابعة؟')) return;
  const { error } = await sb.from('chat_conversation_hides').upsert(
    { conversation_id: id, user_id: currentProfile.id },
    { onConflict: 'conversation_id,user_id' }
  );
  if (error) return showToast('تعذر حذف المحادثة من قائمتك: ' + error.message, true);
  chatActiveConversationId = null;
  localStorage.removeItem('tasairati_chat_conversation');
  const url = new URL(window.location.href);
  url.searchParams.delete('conversation_id');
  url.searchParams.set('tab','chat');
  window.history.replaceState({}, '', url);
  showToast('تم إخفاء المحادثة من قائمتك.');
  await loadChatConversations();
}

async function reportChatConversation() {
  closeChatSettingsMenu();
  const conversation = chatConversationsCache.find(c => String(c.id) === String(chatActiveConversationId));
  if (!conversation || !currentProfile) return;
  const peer = chatPeer(conversation);
  const reason = window.prompt('ما سبب الإبلاغ؟ اكتب: احتيال، إساءة، تحرش، رسائل مزعجة، أو سبب آخر.');
  if (!reason || !reason.trim()) return;
  const details = window.prompt('تفاصيل إضافية (اختياري):') || '';
  const { error } = await sb.from('chat_reports').insert({
    reporter_id: currentProfile.id,
    conversation_id: conversation.id,
    reported_user_id: peer.id,
    reason: reason.trim().slice(0,120),
    details: details.trim().slice(0,2000)
  });
  if (error) return showToast('تعذر إرسال البلاغ: ' + error.message, true);
  showToast('تم إرسال البلاغ للمراجعة. شكراً لمساعدتنا في حماية المجتمع.');
}

async function blockChatPeer() {
  closeChatSettingsMenu();
  const conversation = chatConversationsCache.find(c => String(c.id) === String(chatActiveConversationId));
  if (!conversation || !currentProfile) return;
  const peer = chatPeer(conversation);
  if (!peer.id) return showToast('تعذر تحديد الحساب المراد حظره.', true);
  if (!window.confirm('هل تريد حظر هذا المستخدم في الدردشة؟ سيُمنع تبادل رسائل هذه المحادثة وتختفي من قائمتك.')) return;
  // INSERT ... ON CONFLICT DO NOTHING: chat_user_blocks intentionally grants
  // no UPDATE privilege, so upsert's implicit UPDATE caused the block action to fail.
  const { error } = await sb.from('chat_user_blocks').upsert(
    { blocker_id: currentProfile.id, blocked_id: peer.id },
    { onConflict: 'blocker_id,blocked_id', ignoreDuplicates: true }
  );
  if (error) return showToast('تعذر حظر المستخدم: ' + error.message, true);
  chatActiveConversationId = null;
  localStorage.removeItem('tasairati_chat_conversation');
  const url = new URL(window.location.href);
  url.searchParams.delete('conversation_id');
  url.searchParams.set('tab','chat');
  window.history.replaceState({}, '', url);
  showToast('تم حظر المستخدم ومنع التواصل بينكما.');
  await loadChatConversations();
}

async function sendChatText(event) {
  if (event) event.preventDefault();
  const input = document.getElementById('chat-text-input');
  const content = (input?.value || '').trim();
  if (!content || !chatActiveConversationId) return;
  input.value = '';
  const { error } = await sb.from('chat_messages').insert({
    conversation_id: chatActiveConversationId,
    sender_id: currentProfile.id,
    message_type: 'text',
    content
  });
  if (error) {
    input.value = content;
    showToast('تعذر إرسال الرسالة: ' + error.message, true);
    return;
  }
  await loadChatThread(chatActiveConversationId);
  await loadChatConversations();
}

async function sendChatAttachment(event) {
  const file = event?.target?.files?.[0];
  if (!file || !chatActiveConversationId) return;
  const type = file.type.startsWith('image/') ? 'image' : (file.type.startsWith('video/') ? 'video' : '');
  if (!type) {
    showToast('اختر صورة أو فيديو فقط. للتسجيل الصوتي استخدم زر الميكروفون.', true);
    event.target.value = '';
    return;
  }
  await uploadAndSendChatMedia(file, type);
  event.target.value = '';
}

async function uploadAndSendChatMedia(file, messageType) {
  const max = messageType === 'video' ? 50 * 1024 * 1024 : 12 * 1024 * 1024;
  if (file.size > max) return showToast(messageType === 'video' ? 'حجم الفيديو يتجاوز 50 ميغابايت' : 'حجم الصورة يتجاوز 12 ميغابايت', true);
  const ext = (file.name?.split('.').pop() || (messageType === 'audio' ? 'webm' : messageType === 'video' ? 'mp4' : 'jpg')).replace(/[^a-zA-Z0-9]/g,'').slice(0,8) || 'bin';
  const path = chatActiveConversationId + '/' + currentProfile.id + '/' + Date.now() + '_' + Math.random().toString(36).slice(2,9) + '.' + ext;
  showToast('⏳ جاري رفع الوسائط...');
  const { error: uploadError } = await sb.storage.from('chat-media').upload(path, file, {
    contentType: file.type || (messageType === 'audio' ? 'audio/webm' : 'application/octet-stream'),
    cacheControl: '3600',
    upsert: false
  });
  if (uploadError) return showToast('تعذر رفع الملف: ' + uploadError.message, true);

  const { error } = await sb.from('chat_messages').insert({
    conversation_id: chatActiveConversationId,
    sender_id: currentProfile.id,
    message_type: messageType,
    content: null,
    media_path: path,
    mime_type: file.type || null,
    file_size: file.size || null
  });
  if (error) {
    await sb.storage.from('chat-media').remove([path]);
    return showToast('تعذر إرسال الوسائط: ' + error.message, true);
  }
  await loadChatThread(chatActiveConversationId);
  await loadChatConversations();
}

async function toggleChatRecording() {
  if (chatRecorder && chatRecorder.state === 'recording') {
    chatRecorder.stop();
    return;
  }
  if (!navigator.mediaDevices?.getUserMedia || !window.MediaRecorder) {
    return showToast('التسجيل الصوتي غير مدعوم في هذا المتصفح', true);
  }
  try {
    chatRecordingStream = await navigator.mediaDevices.getUserMedia({ audio: true });
    const mime = ['audio/webm;codecs=opus','audio/webm','audio/mp4'].find(t => MediaRecorder.isTypeSupported?.(t)) || '';
    chatRecorder = new MediaRecorder(chatRecordingStream, mime ? { mimeType: mime } : undefined);
    chatRecordingChunks = [];
    chatRecorder.ondataavailable = e => { if (e.data && e.data.size) chatRecordingChunks.push(e.data); };
    chatRecorder.onstop = async () => {
      const blob = new Blob(chatRecordingChunks, { type: chatRecorder.mimeType || 'audio/webm' });
      chatRecordingStream?.getTracks().forEach(t => t.stop());
      chatRecordingStream = null;
      chatRecorder = null;
      document.getElementById('chat-recording-status')?.classList.add('hidden');
      const btn = document.getElementById('chat-record-btn');
      if (btn) btn.textContent = '🎙️';
      if (blob.size) {
        const ext = blob.type.includes('mp4') ? 'm4a' : 'webm';
        const file = new File([blob], 'voice-message.' + ext, { type: blob.type });
        await uploadAndSendChatMedia(file, 'audio');
      }
    };
    chatRecorder.start();
    document.getElementById('chat-recording-status')?.classList.remove('hidden');
    const btn = document.getElementById('chat-record-btn');
    if (btn) btn.textContent = '⏹️';
  } catch (error) {
    showToast('لم نتمكن من تشغيل الميكروفون. تحقق من إذن المتصفح.', true);
  }
}

async function renderChatFromNotification(conversationId) {
  if (conversationId) {
    chatActiveConversationId = conversationId;
    localStorage.setItem('tasairati_chat_conversation', conversationId);
  }
  switchTab('chat');
}


function ensureVoiceCallModal() {
  let modal = document.getElementById('voice-call-modal');
  if (modal) return modal;
  modal = document.createElement('div');
  modal.id = 'voice-call-modal';
  modal.className = 'hidden fixed inset-0 z-[100] bg-black/80 flex items-center justify-center p-5';
  modal.innerHTML = '<div class="w-full max-w-sm bg-white rounded-3xl p-6 text-center shadow-2xl space-y-4">' +
    '<div class="w-20 h-20 mx-auto rounded-full bg-emerald-100 flex items-center justify-center text-4xl">📞</div>' +
    '<div><h3 id="voice-call-title" class="font-extrabold text-lg text-gray-900">مكالمة صوتية</h3><p id="voice-call-status" class="text-sm text-gray-500 mt-1">جاري الاتصال...</p></div>' +
    '<audio id="voice-call-remote-audio" autoplay playsinline class="hidden"></audio>' +
    '<div id="voice-call-actions" class="grid grid-cols-2 gap-3">' +
      '<button id="voice-call-accept" type="button" onclick="acceptVoiceCall()" class="hidden bg-emerald-600 text-white rounded-xl py-3 font-extrabold">قبول</button>' +
      '<button id="voice-call-reject" type="button" onclick="rejectVoiceCall()" class="hidden bg-gray-200 text-gray-800 rounded-xl py-3 font-extrabold">رفض</button>' +
      '<button id="voice-call-mute" type="button" onclick="toggleVoiceCallMute()" class="hidden bg-gray-100 text-gray-800 rounded-xl py-3 font-extrabold">كتم الميكروفون</button>' +
      '<button id="voice-call-end" type="button" onclick="endVoiceCall()" class="hidden col-span-2 bg-red-600 text-white rounded-xl py-3 font-extrabold">إنهاء المكالمة</button>' +
    '</div><p class="text-[10px] text-gray-400">تحتاج المكالمة إلى السماح باستخدام الميكروفون واتصال إنترنت.</p></div>';
  document.body.appendChild(modal);
  return modal;
}

function showVoiceCallModal(title, status, mode) {
  if (mode === 'active') stopVoiceCallTone();
  const modal = ensureVoiceCallModal();
  modal.classList.remove('hidden');
  document.getElementById('voice-call-title').textContent = title || 'مكالمة صوتية';
  document.getElementById('voice-call-status').textContent = status || '';
  const accept = document.getElementById('voice-call-accept');
  const reject = document.getElementById('voice-call-reject');
  const end = document.getElementById('voice-call-end');
  const mute = document.getElementById('voice-call-mute');
  accept.classList.toggle('hidden', mode !== 'incoming');
  reject.classList.toggle('hidden', mode !== 'incoming');
  end.classList.toggle('hidden', mode !== 'active' && mode !== 'outgoing');
  end.classList.toggle('col-span-2', mode !== 'active');
  mute.classList.toggle('hidden', mode !== 'active');
}

function hideVoiceCallModal() {
  const modal = document.getElementById('voice-call-modal');
  if (modal) modal.classList.add('hidden');
  const audio = document.getElementById('voice-call-remote-audio');
  if (audio) audio.srcObject = null;
}

async function createVoiceCallPeer() {
  let iceServers = VOICE_CALL_ICE_SERVERS;
  try {
    const { data, error } = await sb.functions.invoke('voice-ice-config');
    if (!error && Array.isArray(data?.iceServers) && data.iceServers.length) iceServers = data.iceServers;
  } catch (error) {
    console.warn('Using fallback STUN servers for voice calling:', error);
  }
  const pc = new RTCPeerConnection({ iceServers });
  voiceCallPeerConnection = pc;
  pc.onicecandidate = event => {
    if (!event.candidate) return;
    const candidate = event.candidate.toJSON ? event.candidate.toJSON() : event.candidate;
    if (voiceCallActiveId) sendVoiceCallCandidate(candidate);
    else voiceCallPendingLocalCandidates.push(candidate);
  };
  pc.ontrack = event => {
    const audio = document.getElementById('voice-call-remote-audio');
    if (!audio) return;
    if (event.streams && event.streams[0]) audio.srcObject = event.streams[0];
    else {
      const stream = new MediaStream([event.track]);
      audio.srcObject = stream;
    }
    audio.play().catch(() => {
      const status = document.getElementById('voice-call-status');
      if (status) status.textContent = 'اضغط على الشاشة للسماح بتشغيل الصوت.';
    });
  };
  pc.onconnectionstatechange = () => {
    if (!pc || pc !== voiceCallPeerConnection) return;
    if (pc.connectionState === 'connected') {
      const status = document.getElementById('voice-call-status');
      if (status) status.textContent = 'المكالمة متصلة';
    } else if (pc.connectionState === 'failed') {
      showToast('تعذر إنشاء الاتصال الصوتي. قد تحتاج الشبكة إلى خادم TURN.', true);
      endVoiceCall(true);
    } else if (pc.connectionState === 'disconnected') {
      const status = document.getElementById('voice-call-status');
      if (status) status.textContent = 'انقطع الاتصال مؤقتاً، نحاول إعادة الاتصال...';
    }
  };
  return pc;
}

async function prepareVoiceCallMedia() {
  if (!navigator.mediaDevices?.getUserMedia) throw new Error('المتصفح لا يدعم الوصول إلى الميكروفون.');
  voiceCallLocalStream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true }, video: false });
  voiceCallLocalStream.getTracks().forEach(track => voiceCallPeerConnection.addTrack(track, voiceCallLocalStream));
}

async function subscribeVoiceCallSignals(callId) {
  if (voiceCallSignalChannel) {
    try { await sb.removeChannel(voiceCallSignalChannel); } catch (_) {}
    voiceCallSignalChannel = null;
  }
  voiceCallSeenSignals = new Set();
  voiceCallSignalChannel = sb.channel('tasairati-voice-signals-' + callId)
    .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'voice_call_signals', filter: 'call_id=eq.' + callId }, payload => {
      processVoiceCallSignal(payload.new);
    })
    .subscribe();
  const { data, error } = await sb.from('voice_call_signals').select('*').eq('call_id', callId).order('created_at', { ascending: true }).limit(300);
  if (!error) for (const row of (data || [])) processVoiceCallSignal(row);
}

async function processVoiceCallSignal(signal) {
  if (!signal || signal.signal_type !== 'ice-candidate' || String(signal.sender_id) === String(currentProfile?.id) || voiceCallSeenSignals.has(signal.id)) return;
  voiceCallSeenSignals.add(signal.id);
  if (!voiceCallPeerConnection || !signal.payload) return;
  try {
    const candidate = new RTCIceCandidate(signal.payload);
    if (!voiceCallRemoteDescriptionReady) voiceCallPendingRemoteCandidates.push(candidate);
    else await voiceCallPeerConnection.addIceCandidate(candidate);
  } catch (error) {
    console.warn('Voice call ICE candidate could not be applied:', error);
  }
}

async function flushVoiceCallCandidates() {
  if (!voiceCallPeerConnection || !voiceCallRemoteDescriptionReady) return;
  const pending = voiceCallPendingRemoteCandidates.splice(0);
  for (const candidate of pending) {
    try { await voiceCallPeerConnection.addIceCandidate(candidate); } catch (error) { console.warn('ICE candidate:', error); }
  }
}

async function sendVoiceCallCandidate(candidate) {
  if (!voiceCallActiveId || !currentProfile) {
    voiceCallPendingLocalCandidates.push(candidate);
    return;
  }
  const { error } = await sb.from('voice_call_signals').insert({
    call_id: voiceCallActiveId,
    sender_id: currentProfile.id,
    signal_type: 'ice-candidate',
    payload: candidate
  });
  if (error) console.warn('Voice call candidate was not sent:', error.message);
}

async function flushLocalVoiceCallCandidates() {
  const pending = voiceCallPendingLocalCandidates.splice(0);
  for (const candidate of pending) await sendVoiceCallCandidate(candidate);
}

async function startVoiceCall() {
  if (!sb || !currentProfile || !chatActiveConversationId) return showToast('افتح محادثة أولاً لبدء الاتصال.', true);
  if (voiceCallActiveId) return showToast('توجد مكالمة نشطة بالفعل.', true);
  if (!window.RTCPeerConnection) return showToast('المكالمات الصوتية غير مدعومة في هذا المتصفح.', true);
  const conversation = chatConversationsCache.find(c => String(c.id) === String(chatActiveConversationId));
  if (!conversation) return showToast('تعذر العثور على المحادثة الحالية.', true);
  const peer = chatPeer(conversation);
  try {
    await unlockVoiceCallAudio();
    showVoiceCallModal(peer.name, 'نطلب إذن الميكروفون ونجهز الاتصال...', 'outgoing');
    await createVoiceCallPeer();
    await prepareVoiceCallMedia();
    const offer = await voiceCallPeerConnection.createOffer({ offerToReceiveAudio: true });
    await voiceCallPeerConnection.setLocalDescription(offer);
    const { data, error } = await sb.from('voice_calls').insert({
      conversation_id: chatActiveConversationId,
      caller_id: currentProfile.id,
      callee_id: peer.id,
      status: 'ringing',
      offer: voiceCallPeerConnection.localDescription.toJSON()
    }).select('*').single();
    if (error) throw error;
    voiceCallActiveId = data.id;
    voiceCallActiveRow = data;
    await subscribeVoiceCallSignals(data.id);
    await flushLocalVoiceCallCandidates();
    showVoiceCallModal(peer.name, 'جارٍ الاتصال... انتظر رد الطرف الآخر.', 'outgoing');
    playVoiceCallTone('outgoing');
    voiceCallRingTimer = setTimeout(async () => {
      if (voiceCallActiveId === data.id && voiceCallActiveRow?.status === 'ringing') {
        await sb.from('voice_calls').update({ status: 'missed', ended_at: new Date().toISOString() }).eq('id', data.id);
      }
    }, 45000);
    const { data: latestCall } = await sb.from('voice_calls').select('*').eq('id', data.id).maybeSingle();
    if (latestCall) await handleVoiceCallUpdate(latestCall);
  } catch (error) {
    console.error('Voice call start failed:', error);
    await cleanupVoiceCall();
    showToast('تعذر بدء المكالمة: ' + (error.message || 'تحقق من الميكروفون والاتصال.'), true);
  }
}

async function handleIncomingVoiceCall(call) {
  if (!call || String(call.callee_id) !== String(currentProfile?.id) || call.status !== 'ringing') return;
  if (voiceCallActiveId && String(voiceCallActiveId) !== String(call.id)) {
    await sb.from('voice_calls').update({ status: 'missed', ended_at: new Date().toISOString() }).eq('id', call.id);
    return;
  }
  voiceCallActiveId = call.id;
  voiceCallActiveRow = call;
  const conversation = chatConversationsCache.find(c => String(c.id) === String(call.conversation_id));
  const callerName = conversation ? chatPeer(conversation).name : 'مستخدم تسعيرتي';
  showVoiceCallModal(callerName, 'مكالمة صوتية واردة...', 'incoming');
  playVoiceCallTone('ringing');
  if (voiceCallRingTimer) clearTimeout(voiceCallRingTimer);
  voiceCallRingTimer = setTimeout(async () => {
    if (voiceCallActiveId === call.id && voiceCallActiveRow?.status === 'ringing') {
      await sb.from('voice_calls').update({ status: 'missed', ended_at: new Date().toISOString() }).eq('id', call.id);
    }
  }, 45000);
  if (navigator.vibrate) navigator.vibrate([250, 120, 250]);
}

async function acceptVoiceCall() {
  await unlockVoiceCallAudio();
  stopVoiceCallTone();
  const call = voiceCallActiveRow;
  if (!call || String(call.callee_id) !== String(currentProfile?.id) || call.status !== 'ringing') return;
  try {
    showVoiceCallModal('مكالمة صوتية', 'جارٍ الاتصال...', 'active');
    await createVoiceCallPeer();
    await prepareVoiceCallMedia();
    await subscribeVoiceCallSignals(call.id);
    await voiceCallPeerConnection.setRemoteDescription(new RTCSessionDescription(call.offer));
    voiceCallRemoteDescriptionReady = true;
    await flushVoiceCallCandidates();
    const answer = await voiceCallPeerConnection.createAnswer();
    await voiceCallPeerConnection.setLocalDescription(answer);
    const { data, error } = await sb.from('voice_calls').update({
      status: 'accepted',
      answer: voiceCallPeerConnection.localDescription.toJSON(),
      accepted_at: new Date().toISOString()
    }).eq('id', call.id).select('*').single();
    if (error) throw error;
    voiceCallActiveRow = data;
    await flushLocalVoiceCallCandidates();
    showVoiceCallModal('مكالمة صوتية', 'تم قبول المكالمة، جارٍ توصيل الصوت...', 'active');
  } catch (error) {
    console.error('Voice call accept failed:', error);
    await sb.from('voice_calls').update({ status: 'failed', ended_at: new Date().toISOString() }).eq('id', call.id);
    await cleanupVoiceCall();
    showToast('تعذر قبول المكالمة: ' + (error.message || 'تحقق من إذن الميكروفون.'), true);
  }
}

function toggleVoiceCallMute() {
  if (!voiceCallLocalStream) return;
  const tracks = voiceCallLocalStream.getAudioTracks();
  if (!tracks.length) return;
  const nextEnabled = !tracks[0].enabled;
  tracks.forEach(track => { track.enabled = nextEnabled; });
  const button = document.getElementById('voice-call-mute');
  if (button) button.textContent = nextEnabled ? 'كتم الميكروفون' : 'تشغيل الميكروفون';
}

async function rejectVoiceCall() {
  const id = voiceCallActiveId;
  if (!id) return;
  voiceCallFinishing = true;
  try {
    await sb.from('voice_calls').update({ status: 'rejected', ended_at: new Date().toISOString() }).eq('id', id);
    await playVoiceCallTone('ended');
    await new Promise(resolve => setTimeout(resolve, 620));
  } finally {
    await cleanupVoiceCall();
  }
}

async function endVoiceCall(silent) {
  stopVoiceCallTone();
  const id = voiceCallActiveId;
  if (id && !voiceCallFinishing) {
    voiceCallFinishing = true;
    try {
      await sb.from('voice_calls').update({ status: 'ended', ended_at: new Date().toISOString() }).eq('id', id);
    } catch (_) {}
  }
  if (id) {
    await playVoiceCallTone('ended');
    await new Promise(resolve => setTimeout(resolve, 620));
  }
  await cleanupVoiceCall();
  if (!silent && id) showToast('تم إنهاء المكالمة.');
}

async function cleanupVoiceCall() {
  stopVoiceCallTone();
  if (voiceCallRingTimer) {
    clearTimeout(voiceCallRingTimer);
    voiceCallRingTimer = null;
  }
  if (voiceCallSignalChannel) {
    try { await sb.removeChannel(voiceCallSignalChannel); } catch (_) {}
    voiceCallSignalChannel = null;
  }
  if (voiceCallPeerConnection) {
    try { voiceCallPeerConnection.onicecandidate = null; voiceCallPeerConnection.ontrack = null; voiceCallPeerConnection.close(); } catch (_) {}
    voiceCallPeerConnection = null;
  }
  if (voiceCallLocalStream) {
    voiceCallLocalStream.getTracks().forEach(track => track.stop());
    voiceCallLocalStream = null;
  }
  voiceCallActiveId = null;
  voiceCallActiveRow = null;
  voiceCallPendingLocalCandidates = [];
  voiceCallPendingRemoteCandidates = [];
  voiceCallSeenSignals = new Set();
  voiceCallRemoteDescriptionReady = false;
  voiceCallFinishing = false;
  hideVoiceCallModal();
}

async function handleVoiceCallUpdate(call) {
  if (!call || !voiceCallActiveId || String(call.id) !== String(voiceCallActiveId)) return;
  voiceCallActiveRow = call;
  if (call.status === 'accepted') stopVoiceCallTone();
  if (['rejected','ended','missed','failed'].includes(call.status) && !voiceCallFinishing) {
    playVoiceCallTone('ended');
  }
  if (call.status === 'accepted' && String(call.caller_id) === String(currentProfile?.id) && call.answer && voiceCallPeerConnection && !voiceCallRemoteDescriptionReady) {
    try {
      await voiceCallPeerConnection.setRemoteDescription(new RTCSessionDescription(call.answer));
      voiceCallRemoteDescriptionReady = true;
      await flushVoiceCallCandidates();
      showVoiceCallModal('مكالمة صوتية', 'تم قبول المكالمة، جارٍ توصيل الصوت...', 'active');
    } catch (error) {
      console.error('Voice call answer failed:', error);
      showToast('تعذر إكمال الاتصال الصوتي.', true);
      await endVoiceCall(true);
    }
  }
  if (['rejected','ended','missed','failed'].includes(call.status)) {
    const message = call.status === 'rejected' ? 'تم رفض المكالمة.' : call.status === 'missed' ? 'لم يتم الرد على المكالمة.' : call.status === 'failed' ? 'تعذر إنشاء المكالمة.' : 'انتهت المكالمة.';
    const status = document.getElementById('voice-call-status');
    if (status) status.textContent = message;
    setTimeout(async () => {
      await cleanupVoiceCall();
      if (String(chatActiveConversationId || '') === String(call.conversation_id || '')) await loadChatThread(chatActiveConversationId);
    }, 900);
  }
}
