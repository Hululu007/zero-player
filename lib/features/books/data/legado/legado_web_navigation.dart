// Navigation is an observation inside the isolated page. It never follows
// a link, starts a browser, or changes the base used by subsequent requests.
const legadoPageNavigation = r'''
  const navigate=target=>{if(__zpNavigation)call('navigate',0,String(target));};
  const loc={...__zpLocation,toString(){return this.href;}};
  if(__zpNavigation){
    loc.assign=loc.replace=navigate;
    loc.reload=noop;
    for(const key of ['href','pathname','search','protocol','host','hostname','port','hash']){
      Object.defineProperty(loc,key,{
        get:()=>__zpLocation[key],
        set(value){
          if(key==='href')return navigate(value);
          const next=new URL(__zpLocation.href);
          next[key]=value;
          navigate(next.href);
        }
      });
    }
  }
  Object.freeze(loc);
  const setupNavigation=()=>{
    if(!__zpNavigation)return;
    globalThis.open=(url)=>{if(url)navigate(url);return null;};
    for(const target of [globalThis,doc]){
      Object.defineProperty(target,'location',{get:()=>loc,set:navigate});
    }
  };
  // Evaluate the first valid refresh directive after the document loads.
  // Its virtual timer competes with page scripts and the delayed trigger.
  const scheduleRefresh=()=>{
    if(!__zpNavigation)return;
    for(const tag of doc.querySelectorAll('meta[http-equiv][content]')){
      if(tag.getAttribute('http-equiv').trim().toLowerCase()!=='refresh')continue;
      const m=/^\s*(\d+(?:\.\d*)?)\s*[;,]\s*(?:url\s*=\s*)?(.+?)\s*$/i.exec(
        tag.getAttribute('content'));
      if(!m)continue;
      const url=m[2].replace(/^(['"])(.*)\1$/,'$2');
      later(()=>navigate(url),Number(m[1])*1000);
      break;
    }
  };
  const pageClick=el=>{
    if(!emit(el,'click',true)||!__zpNavigation)return;
    const link=el.closest('a[href],area[href]');
    if(link && !link.hasAttribute('download'))navigate(link.getAttribute('href'));
  };
''';
