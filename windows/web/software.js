'use strict'

const vendors = {oracle:'Oracle JDK',temurin:'Eclipse Temurin',zulu:'Azul Zulu'}
const oracleLink='<a href="https://www.oracle.com/cn/java/technologies/downloads/" target="_blank" rel="noopener noreferrer">Oracle 中国区下载与使用条款</a>'
const vendorLabel=v=>vendors[v]||(v==='openjdk'?'OpenJDK':v==='other'?'其他发行版':v==='unknown'?'发行商未知':'')
const actions = {install:'安装',remove:'移除',restore:'还原'}
const cache = new Map()
let javaVendor='oracle'
let catalog=null
const vendorFor=t=>t==='java'?javaVendor:''
const sourceFor=t=>vendors[vendorFor(t)]||sources[t]

function library(){
  return '<div class="row title"><h2>本机软件</h2><small>'+(home.local||[]).length+' 个版本</small>'+
    button('refresh','refresh-cw','重新扫描','end')+'</div>'+
    (home.job.Running?button('jobs','list-checks','正在'+actions[home.job.Action]+' '+esc(home.job.Tool)+' '+esc(home.job.Version)+' · 查看任务','active'):'')+
    keys.map(entry).join('')+
    '<p class="muted break version">安装目录　'+esc(home.base)+'</p>'
}

function entry(t) {
  const source = t==='java'
    ? '<select data-vendor aria-label="JDK 发行商">'+Object.entries(vendors).map(([id,v])=>'<option value="'+id+'" '+(javaVendor===id?'selected':'')+'>'+v+'</option>').join('')+'</select>'
    : '<small>'+sources[t]+'</small>'
  const drawer = catalog?.tool===t
  const controls = '<input class="end" aria-label="'+title[t]+' 版本" data-version="'+t+'" value="'+esc(versions[t])+'">'+
    (drawer?button('close-list','x','收起列表'):button('browse','list-checks','在线版本','',t))+
    button('install','download','安装','primary',t)
  const entries = local(t).map(item=>{
    const id=home.local.indexOf(item)
    const current=selected[t]?.home===item.home
    const bound=item.projects?.length
    const badges=(item.vendor?'<small>'+esc(vendorLabel(item.vendor))+'</small>':'')+
      (current?'<span class="badge ok">当前项目</span>':'')+
      (bound?'<span class="badge blue" title="'+esc(item.projects.join('\n'))+'">'+bound+' 个项目</span>':'')
    return '<div class="version row"><b>'+esc(item.version)+'</b>'+badges+
      '<small class="truncate" title="'+esc(item.home)+'">'+esc(item.home)+'</small>'+
      (project&&!wrapper(t)&&!current?button('pick','arrow-right','选用','',id):'')+
      (item.managed?button('remove','x','移除','remove',id):'')+'</div>'
  }).join('')
  return '<section class="lib"><div class="row">'+tool(t)+source+controls+'</div>'+
    (drawer?catalogPanel():'')+(entries||'<div class="version muted">暂未发现本机安装</div>')+'</section>'
}

function closeCatalog(){
  catalog?.controller.abort()
  catalog=null
}
async function browse(t,force=false){
  closeCatalog()
  const vendor=vendorFor(t)
  const key=t+'/'+vendor
  const current={tool:t,query:'',controller:new AbortController()}
  catalog=current
  if(!force)current.items=cache.get(key)
  render()
  if(current.items)return
  try{
    const response=await api('list',{tool:t,vendor},current.controller.signal)
    const items=(response.versions||[]).filter(v=>typeof v==='string'&&/^[1-9]\d{0,2}(\.\d{1,5}){0,3}$/.test(v))
    if(!items.length)throw Error('未找到适用于 Windows x64 的发行包')
    current.items=items
    cache.set(key,items)
  }catch(e){
    current.error=e.message
  }
  if(catalog===current && $('#catalog'))$('#catalog').outerHTML=catalogPanel()
}
function catalogPanel(){
  const c=catalog
  const heading='<div class="row"><strong>'+sourceFor(c.tool)+'</strong><small>Windows x64</small>'
  let body
  if(c.error){
    body=heading+button('reload-list','refresh-cw','重试','end',c.tool)+'</div><p class="warn break">'+esc(c.error)+'</p>'+(vendorFor(c.tool)==='oracle'?oracleLink:'')
  }else if(!c.items){
    body=heading+'<small class="end" role="status">正在获取版本列表…</small></div><progress></progress>'
  }else{
    body=heading+'<input type="search" id="version-filter" placeholder="筛选版本号" aria-label="筛选版本号" class="end" value="'+esc(c.query)+'">'+button('reload-list','refresh-cw','刷新','',c.tool)+'</div><div id="version-choices">'+choices()+'</div>'
  }
  return '<section id="catalog">'+body+'</section>'
}
function choices(){
  const c=catalog
  const matches=c.items.filter(v=>v.includes(c.query))
  if(!matches.length)return '<p class="muted">没有匹配版本</p>'
  return '<small>'+matches.length+' 个版本</small><div class="choices">'+matches.map(v=>button('choose-version','',v,v===versions[c.tool]?'active':'',v)).join('')+'</div>'
}
document.addEventListener('input',e=>{
  if(e.target.id!=='version-filter'||!catalog)return
  catalog.query=e.target.value.trim()
  $('#version-choices').innerHTML=choices()
})
document.addEventListener('change',e=>{
  if(!e.target.hasAttribute('data-vendor'))return
  javaVendor=e.target.value
  if(catalog?.tool==='java')browse('java')
})

async function startTask(action,request){
  if(home.job.Running)throw Error('请先等待当前任务完成')
  closeCatalog()
  home.job=await api(action,request)
  page='jobs'
  render()
  message('正在'+actions[action]+' '+title[home.job.Tool])
}
function jobs(){
  const j=home.job
  const logs=j.Logs||[]
  const state=j.Cancelling?'正在取消':j.Running?'进行中':j.Error?'未完成':logs.length?'已完成':'暂无任务'
  const cancel=j.Running&&j.Action==='install'&&!j.Cancelling
  const controls=cancel?button('cancel','square','取消下载','end'):j.Error&&j.Action==='install'?button('retry','refresh-cw','重试','end'):''
  const recent=(home.removed||[]).map(r=>'<div class="row service">'+tool(r.Tool)+'<b>'+esc(r.Version)+'</b><small>'+esc(vendors[r.Vendor])+'</small>'+button('restore','refresh-cw','还原','end',esc(r.Token))+'</div>').join('')
  const installed=home.local?.findIndex(v=>v.home===j.Home)
  const use=installed>=0&&project&&!wrapper(j.Tool)&&!j.Error&&!j.Running&&j.Action==='install'
  return '<div class="row title"><h2>下载与管理</h2>'+button('library','package','软件中心','end')+'</div>'+
    '<div class="row">'+(j.Tool?tool(j.Tool)+'<b>'+esc(j.Version)+'</b><small>'+esc(vendors[j.Vendor])+'</small>':'')+'<span class="badge '+(j.Error?'warn':j.Running?'blue':'muted')+'">'+(actions[j.Action]||'')+state+'</span>'+controls+
    (use?button('pick','arrow-right','选用于当前项目','end',installed):'')+'</div>'+
    (j.Running?'<progress id="download"></progress>':'')+
    (logs.length?'<div class="log" role="log">'+esc(logs.join('\n'))+'</div>':'')+
    '<p class="warn break">'+esc(j.Error)+'</p>'+(j.Error&&j.Vendor==='oracle'?'<p>需登录的版本请从官方入口获取。'+oracleLink+'</p>':'')+
    (recent?'<h3>回收区</h3>'+recent:'')
}
function updateJob(){
  const current=home.job
  const log=$('#view .log')
  if(!log){render();return}
  const pinned=log.scrollHeight-log.scrollTop-log.clientHeight<16
  log.textContent=current.Logs.join('\n')
  if(pinned)log.scrollTop=log.scrollHeight
  const progress=$('#download')
  const percent=current.Logs.at(-1)?.match(/(\d+(?:\.\d+)?)\s*%/)
  if(progress&&percent)progress.value=Math.min(1,Number(percent[1])/100)
}
