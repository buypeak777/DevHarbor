'use strict'
const $ = s => document.querySelector(s)
const esc = s => String(s ?? '').replace(/[<>&"']/g, x=>({'<':'&lt;','>':'&gt;','&':'&amp;','"':'&quot;',"'":'&#39;'}[x]))
const icon = i => '<svg aria-hidden="true"><use href="icons.svg#'+i+'"></use></svg>'
const button = (a,i,label,cls='',id='') => '<button data-action="'+a+'" class="'+cls+'" data-id="'+id+'">'+(i?icon(i):'')+label+'</button>'
const title = {java:'Java JDK',maven:'Maven',gradle:'Gradle',node:'Node.js'}
const symbols = {java:'coffee',maven:'box',gradle:'hammer',node:'hexagon'}
const sources = {java:'Oracle JDK',maven:'Maven Central',gradle:'Gradle',node:'nodejs.org'}
const versions = {java:'25',maven:'3.9.11',gradle:'8.14.3',node:'22'}
const keys = Object.keys(title)
const pages={project:'项目工作台', library:'软件中心',jobs:'下载与管理'}
const tool = t=>'<span class="tool"><span class="symbol-tool '+t+'">'+icon(symbols[t])+'</span>'+title[t]+'</span>'
const name = p=>p.split(/[\\/]/).filter(Boolean).pop() || p
const message = s=>{$('#message').textContent=s;$('#message').title=s}
const key = location.hash.slice(1) || sessionStorage.getItem('access')
if (key) sessionStorage.setItem('access',key)
history.replaceState(null,'',location.pathname)
let home,project,page='library',editing=false,dirty=false,busy=false,closed=false
let selected={},conflict='',values={},paths={}
const local=t=>(home.local||[]).filter(v=>v.tool===t)
const wrapper=t=>project.report.wrappers?.[t]
const snapshot=()=>({root:project.root,tools:values,paths,declared:project.declared})

async function api(action, args={}, signal) {
  const res=await fetch('/api',{method:'POST',headers:{'X-DevHarbor':key,'Content-Type':'application/json'},body:JSON.stringify({action,...args}),signal})
  if(!res.ok) throw Error(res.status===403?'连接已过期，请重新打开 DevHarbor':(await res.text()).trim())
  return res.json()
}
function confirmAction(heading,text,accept='确定',oracle=false) {
  const d=$('#dialog')
  if(d.open)return Promise.resolve(false)
  d.innerHTML='<form method="dialog"><h3>'+esc(heading)+'</h3><p>'+esc(text)+'</p><div class="row">'+(accept?'<button value="no">取消</button>':'')+'<button class="primary" value="yes">'+esc(accept||'关闭')+'</button></div></form>'
  if(oracle)d.querySelector('p').insertAdjacentHTML('beforeend','<br><br>下载前请核对该版本的许可和使用条件。<br>'+oracleLink)
  d.returnValue=''
  d.showModal()
  return new Promise(resolve=>{d.onclose=()=>resolve(d.returnValue==='yes')})
}
function problem(e){message(e.message);return confirmAction('DevHarbor',e.message,null)}
async function check(){
  if(!project)return
  const result=await api('check',snapshot())
  selected=result.selected||{}
  conflict=result.conflict
}
async function refresh() {
  home=await api('home')
  await check()
  render()
}
async function openProject(root) {
  if(dirty && !await confirmAction('放弃未保存的版本选择？','重新检测会使用上次保存的方案。','放弃更改'))return
  const next=await api(root?'scan':'choose',{root})
  if(!next)return
  project=next
  home.recent=project.recent
  values={...project.profile.Tools}
  paths={...project.profile.Paths}
  for(const t of keys)if(wrapper(t)){delete values[t];delete paths[t]}
  dirty=!!project.changed?.length
  editing=false
  page='project'
  await refresh()
  message(dirty?'项目声明已变化，请核对后保存':'已检测 '+name(project.root))
}
function status(t){
  const required=(t==='java'&&(project.report.gradle||project.report.maven))||project.report[t]===true
  if(wrapper(t))return ['blue','项目自带']
  if(!values[t])return required?['warn','待选择']:['muted','未指定']
  if(t==='java'&&conflict)return ['warn','版本冲突']
  return selected[t]?['ok','已匹配']:['warn','缺少版本']
}
function tableRow(t){
  const [cls,state]=status(t)
  const target=wrapper(t)||values[t]
  const options=local(t).map(v=>'<option value="'+home.local.indexOf(v)+'" title="'+esc(v.home)+'" '+(v.home===paths[t]?'selected':'')+'>'+esc(v.version)+' · '+esc(vendorLabel(v.vendor)||v.home)+'</option>').join('')
  const edit=editing&&!wrapper(t)
  const field=edit?'<input aria-label="'+title[t]+' 目标版本" data-goal="'+t+'" placeholder="'+esc(versions[t])+'" value="'+esc(values[t])+'">':esc(target||'–')
  const automatic=!paths[t]&&selected[t]?'自动 · '+esc(selected[t].version):'自动匹配'
  const candidate=selected[t]||local(t).find(v=>t!=='java'||v.vendor==='oracle')
  const choice=edit?'<select aria-label="'+title[t]+' 本机版本" data-pick="'+t+'"><option value="">'+automatic+'</option>'+options+'</select>':wrapper(t)?'Wrapper':esc(candidate?.version||'–')+(candidate?.vendor?' <small>'+esc(vendorLabel(candidate.vendor))+'</small>':'')
  const badge=edit&&values[t]&&!selected[t]?button('missing','download','安装','',t):'<span class="badge '+cls+'">'+state+'</span>'
  return '<tr><td>'+tool(t)+'</td><td>'+field+'</td><td title="'+esc(selected[t]?.home)+'">'+choice+'</td><td>'+badge+'</td></tr>'
}
function dashboard(){
  const report=project.report
  const targets=keys.filter(t=>!wrapper(t)&&status(t)[0]!=='muted')
  const done=targets.filter(t=>status(t)[0]==='ok').length
  const line=s=>'<p class="muted">'+esc(s)+'</p>'
  const tab=(k,t,on)=>button(k,'',t,'tab '+(on?'active':''))
  return '<div class="row title"><span class="symbol">'+icon('folder')+'</span><div class="truncate"><h2 class="truncate">'+esc(name(project.root))+'</h2><small title="'+esc(project.root)+'">'+esc(project.root)+'</small></div>'+button('rescan','refresh-cw','重新检测','end')+(editing?button('save','save','保存方案','primary'):button('edit','settings-2','管理版本','primary'))+'</div>'+
  '<div class="tabs">'+tab('overview','环境概览',!editing)+tab('edit','开发工具',editing)+'</div><div class="split"><div><h3>开发工具</h3>'+
  '<div class="tablewrap"><table><thead><tr><th>工具</th><th>项目目标</th><th>本机候选</th><th>检测结果</th></tr></thead><tbody>'+keys.map(tableRow).join('')+'</tbody></table></div>'+
  (editing?button('reset','refresh-cw','恢复项目声明'):'<h3>中间件声明</h3>'+((report.services||[]).map(s=>'<div class="row service">'+icon('database')+esc(s)+'<small class="end">配置已识别</small></div>').join('')||line('未找到明确的服务配置')))+
  '<details><summary>版本依据</summary>'+(report.clues||[]).map(line).join('')+'</details></div>'+
  '<div class="inspector"><h3>检测结果</h3><div class="row"><span class="counts">'+done+' / '+targets.length+'</span><small>本机工具匹配</small></div>'+
  targets.filter(t=>status(t)[0]==='warn').map(t=>'<p class="warn">'+title[t]+' '+esc(values[t])+' · '+status(t)[1]+'</p>').join('')+
  (project.changed?.length?'<p class="warn">'+project.changed.map(t=>title[t]).join('、')+' 声明已更新，保存后生效。</p>':'')+
  (conflict?'<p class="warn">'+esc(conflict)+'</p>':'')+(report.warnings||[]).map(line).join('')+
  '<hr><h3>常用操作</h3>'+button('terminal','terminal','独立终端','side-link')+button('import','download','导入环境方案','side-link')+button('export','upload','导出环境方案','side-link')+'</div></div>'
}
function render(){
  $('#location').textContent=pages[page]
  $('#state').textContent=dirty?'项目方案未保存':''
  $('#nav').innerHTML=Object.keys(pages).map((k,i)=>button(k,['layout-dashboard','package','list-checks'][i],pages[k],page===k?'active':'')).join('')
  $('#recent').innerHTML=(home.recent||[]).map((p,i)=>button('recent','folder','<span class="truncate" title="'+esc(p)+'">'+esc(name(p))+'</span>',page==='project'&&project.root===p?'active':'',i)).join('')||'<p class="muted">暂无最近项目</p>'
  $('#view').innerHTML=page==='library'?library():page==='jobs'?jobs():dashboard()
}

function pick(index){
  const v=home.local[index]
  values[v.tool]=v.version
  paths[v.tool]=v.home
  dirty=true
}
function recipe(data){
  if(!data||data.schema!==1||Object.keys(data).length!==2||!data.tools||!Object.keys(data.tools).length||
    !Object.entries(data.tools).every(([k,v])=>keys.includes(k)&&typeof v==='string'&&/^[1-9]\d{0,2}(\.\d{1,5}){0,3}$/.test(v)))throw Error('方案只接受已知工具和数字版本')
  return data.tools
}
async function act(action,id){
  if(action==='open'||(action==='project'&&!project))return openProject()
  if(action==='recent')return openProject(home.recent[id])
  if(action==='rescan')return openProject(project.root)
  if(action==='refresh'){await refresh();message('已重新扫描');return}
  if(Object.hasOwn(pages,action))page=action
  if(action==='edit'||action==='overview')editing=action==='edit'
  if(action==='reset'){values={...project.report.versions};paths={};for(const t of keys)if(wrapper(t))delete values[t];dirty=true;await check()}
  if(action==='save'){await api('save',snapshot());dirty=false;project.changed=[];message('已保存 '+name(project.root)+' 的方案');await refresh();return}
  if(action==='pick'){pick(id);page='project';editing=true;await check()}
  if(action==='browse'||action==='reload-list'){browse(id,action==='reload-list');return}
  if(action==='close-list'){closeCatalog();render();return}
  if(action==='choose-version'){
    versions[catalog.tool]=id
    closeCatalog()
    render()
    return
  }
  if(action==='install'||action==='missing'||action==='retry'){
    const j=home.job
    const t=action==='retry'?j.Tool:id
    const version=action==='retry'?j.Version:action==='missing'?values[t]:versions[t]
    const vendor=action==='retry'?j.Vendor:vendorFor(t)
    if(!await confirmAction('安装 '+(vendors[vendor]||title[t])+' '+version+'？',(vendors[vendor]||sources[t])+' · Windows x64\n'+home.base,'确认安装',vendor==='oracle'))return
    await startTask('install',{tool:t,version,vendor})
    return
  }
  if(action==='remove'){
    const item=home.local[id]
    if(!item?.managed)return
    if(item.projects?.length)throw Error('请先切换这些项目的版本绑定。\n'+item.projects.join('\n'))
    if(selected[item.tool]?.home===item.home)throw Error('当前项目正在使用此版本，请先切换。')
    if(!await confirmAction('移除 '+title[item.tool]+' '+item.version+'？',item.home+'\n将移入 DevHarbor 回收区，可在下载与管理中还原。','移除'))return
    await startTask('remove',{tool:item.tool,home:item.home,paths})
    return
  }
  if(action==='restore'){await startTask('restore',{token:id});return}
  if(action==='cancel'){home.job=await api('cancel');render();return}
  if(action==='terminal'){
    if(!await confirmAction('打开独立终端？',project.root+'\n'+Object.values(selected).map(v=>title[v.tool]+' '+v.version).join(' · '),'打开'))return
    await api('terminal',snapshot());message('已打开独立终端')
  }
  if(action==='import'){$('#file').click();return}
  if(action==='export'){
    const data={schema:1,tools:values}
    recipe(data)
    const a=document.createElement('a')
    a.href=URL.createObjectURL(new Blob([JSON.stringify(data,null,2)],{type:'application/json'}))
    a.download='devharbor.json'
    a.click()
    setTimeout(()=>URL.revokeObjectURL(a.href),2000)
    return
  }
  if(action==='exit'){
    if(!await confirmAction('退出 DevHarbor？',dirty?'未保存的更改会丢失。':'本机工作台将停止运行。','退出'))return
    await api('exit')
    closed=true;sessionStorage.removeItem('access')
    document.body.textContent='DevHarbor 已退出，可以关闭页面。'
    return
  }
  render()
}
document.addEventListener('click',async e=>{
  const b=e.target.closest('[data-action]')
  if(!b||busy)return
  busy=true
  try{await act(b.dataset.action,b.dataset.id)}catch(e){await problem(e)}finally{busy=false}
})
document.addEventListener('input',e=>{
  const t=e.target.dataset.version, goal=e.target.dataset.goal
  if(t)versions[t]=e.target.value.trim()
  if(goal){
    delete paths[goal]
    if(e.target.value.trim())values[goal]=e.target.value.trim()
    else delete values[goal]
    dirty=true
    $('#state').textContent='项目方案未保存'
  }
})
document.addEventListener('change',async e=>{
  const field=e.target
  try{
    if(field.id==='file'){
      const file=field.files[0]
      if(!file)return
      field.value=''
      if(file.size>=8192)throw Error('方案过大')
      const incoming=recipe(JSON.parse(await file.text()))
      if(!await confirmAction('合并工具版本？',Object.entries(incoming).map(([t,v])=>title[t]+' '+v+(wrapper(t)?'（沿用 Wrapper）':'')).join('\n'),'合并'))return
      for(const [t,v] of Object.entries(incoming))if(!wrapper(t)){values[t]=v;delete paths[t]}
      dirty=true;editing=true;page='project'
    }else if(field.dataset.pick){
      if(field.value===''){delete paths[field.dataset.pick];dirty=true}
      else pick(field.value)
    }else if(!field.dataset.goal)return
    await check()
    if(field.dataset.goal){
      if(!busy&&page==='project'&&editing) {
        const row=field.closest('tr')
        if(row?.isConnected){
          row.outerHTML=tableRow(field.dataset.goal)
          const template=document.createElement('template')
          template.innerHTML=dashboard()
          $('.inspector').replaceWith(template.content.querySelector('.inspector'))
        }
      }
      return
    }
    render()
  }catch(e){await problem(e)}
})
async function poll(){
  if(closed)return
  try{
    if(!busy&&home){
      const was=home.job.Running
      const current=await api('status')
      home.job=current
      if(was&&!current.Running){
        await refresh()
        message(current.Error||actions[current.Action]+'完成')
      }else if(current.Running){
        if(page==='jobs')updateJob()
        message(current.Logs.at(-1))
      }
    }
  }catch(e){message('连接已断开，请重新启动 DevHarbor');return}
  setTimeout(poll,home?.job.Running?900:4000)
}
for(const el of document.querySelectorAll('[data-icon]'))el.innerHTML=icon(el.dataset.icon)
refresh().then(()=>{message('本机已连接');poll()}).catch(problem)
