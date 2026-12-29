-- Main: arranca o jogo e liga os serviços entre si.
-- Toda a gravação passa por savePlayer() -> DataService (um único sistema de gravação).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.GrowAPet.Config)
local Remotes = ReplicatedStorage.GrowAPet.Remotes

-- Global Messages System
local MessagingService = game:GetService("MessagingService")
local TextService = game:GetService("TextService")

local CHAT_ADMIN_ID = require(script.Parent:WaitForChild("Modules"):WaitForChild("AdminConfig")).AdminUserId
local CHAT_TOPIC = "GrowAPet_GlobalMessages_V1"
local ChatCommandEvent = Remotes:WaitForChild("ChatCommandEvent")

-- Receber mensagens globais dos outros servidores
task.spawn(function()
	local success, err = pcall(function()
		MessagingService:SubscribeAsync(CHAT_TOPIC, function(message)
			ChatCommandEvent:FireAllClients(message.Data)
		end)
	end)

	if not success then
		warn("[GlobalMessages] Subscription error:", err)
	end
end)

-- Receber comandos dos administradores
ChatCommandEvent.OnServerEvent:Connect(function(player, mode, message)
	if player.UserId ~= CHAT_ADMIN_ID then return end
	if typeof(message) ~= "string" then return end

	message = message:sub(1, 200)
	if message:match("^%s*$") then return end

	-- Filtrar a mensagem antes de a mostrar aos jogadores
	local success, filteredMessage = pcall(function()
		local result = TextService:FilterStringAsync(message, player.UserId)
		return result:GetNonChatStringForBroadcastAsync()
	end)

	if not success then
		warn("[GlobalMessages] Filtering failed")
		return
	end

	if mode == "local" then
		ChatCommandEvent:FireAllClients(filteredMessage)

	elseif mode == "global" then
		local published, err = pcall(function()
			MessagingService:PublishAsync(CHAT_TOPIC, filteredMessage)
		end)

		if not published then
			warn("[GlobalMessages] Publish failed:", err)
		end
	end
end)

local Modules = script.Parent:WaitForChild("Modules")
local GardenService = require(Modules.GardenService)
local InventoryService = require(Modules.InventoryService)
local EggService = require(Modules.EggService)
local PetService = require(Modules.PetService)
local ShopService = require(Modules.ShopService)
local DataService = require(Modules.DataService)
local SellService = require(Modules.SellService)
local InventoryActionService = require(Modules.InventoryActionService)
local ResourceShopService = require(Modules.ResourceShopService)
local DayCycleService = require(Modules.DayCycleService)
local PetStationService = require(Modules.PetStationService)
local DailyRewardService = require(Modules.DailyRewardService)
local LeaderboardService = require(Modules.LeaderboardService)
local TutorialService = require(Modules.TutorialService)
local RewardService = require(Modules.RewardService)
local AchievementService = require(Modules.AchievementService)
local TitleService = require(Modules.TitleService)
local CollectionService = require(Modules.CollectionService)
local QuestService = require(Modules.QuestService)
local FruitService = require(Modules.FruitService)
local VendorService = require(Modules.VendorService)
local TradeService = require(Modules.TradeService)
local AdminService = require(Modules.AdminService)

GardenService.Init()
GardenService.OnSlotTriggered = EggService.Plant
PetStationService.Init()
DailyRewardService.Init()
PetService.Init()
ShopService.Init()
ResourceShopService.Init()
SellService.Init()
InventoryActionService.Init()
DayCycleService.Init()
EggService.Init()
LeaderboardService.Init()
TutorialService.Init()
RewardService.Init()
AchievementService.Init()
TitleService.Init()
CollectionService.Init()
QuestService.Init()
FruitService.Init()
VendorService.Init()
TradeService.Init()
AdminService.Init()

-- O jogador escolhe que recurso quer usar nos ovos ("" = nenhum)
Remotes.SelectResource.OnServerEvent:Connect(function(player, resourceId)
	if resourceId == "" then
		InventoryService.SetSelectedResource(player, nil)
	elseif typeof(resourceId) == "string" then
		InventoryService.SetSelectedResource(player, resourceId)
	end
end)

-- O jogador escolhe que ovo quer plantar a seguir (validado no InventoryService)
Remotes.SelectEgg.OnServerEvent:Connect(function(player, eggType)
	if typeof(eggType) == "string" then
		InventoryService.SetSelectedEgg(player, eggType)
	end
end)

---------------------------------------------------------------- Gravação
-- Junta tudo o que é gravado: moedas, ovos, animais (InventoryService) + ovos plantados (EggService)
local function buildSaveData(player: Player)
	local data = InventoryService.Export(player)
	if not data then return nil end
	data.PlantedEggs = EggService.ExportPlanted(player)
	data.PetStations = PetStationService.Export(player)
	data.DailyRewards = DailyRewardService.Export(player)
	data.Stats = LeaderboardService.Export(player) -- tempo de jogo, ovos comprados, animais vendidos
	data.Tutorial = TutorialService.Export(player) -- progresso do tutorial + marca da recompensa
	data.Achievements = AchievementService.Export(player) -- conquistas: progresso, desbloqueadas, recompensas recolhidas
	data.Rewards = RewardService.Export(player) -- recompensas especiais e títulos: quais tem e quais estão equipados
	data.Collection = CollectionService.Export(player) -- livro da coleção: recompensas recolhidas (as descobertas vão em Achievements)
	data.Titles = TitleService.Export(player) -- progresso dos títulos (jardins, jogadores encontrados, dias...)
	data.FruitState = FruitService.Export(player) -- frutas: árvores ainda a crescer e efeitos ativos (as quantidades vão em Fruits)
	data.TradeHistory = TradeService.Export(player) -- últimas trocas (a troca a meio, se houver, vai em PendingTrade: InventoryService)
	data.Quests = QuestService.Export(player) -- missões diárias e semanais: quais são, progresso, recolhidas, período
	return data
end

local function savePlayer(player: Player, releaseSession: boolean?)
	if not DataService.IsLoaded(player) then
		return false
	end
	-- os dados só se juntam no momento de escrever: assim uma gravação que esteve à espera leva sempre o estado mais recente
	return DataService.Save(player, function() return buildSaveData(player) end, releaseSession)
end

-- Gravação pouco depois de qualquer alteração (compra, venda, plantar, nascer...).
-- Várias alterações seguidas são agrupadas numa só gravação.
local SAVE_DELAY = 8
local pendingSave = {}
local function scheduleSave(player: Player)
	if pendingSave[player] or not DataService.IsLoaded(player) then return end
	pendingSave[player] = true
	task.delay(SAVE_DELAY, function()
		pendingSave[player] = nil
		if player.Parent then
			savePlayer(player, false)
		end
	end)
end
InventoryService.Changed.Event:Connect(scheduleSave)
-- Só compras e vendas concluídas chegam aqui (contadas uma vez, no servidor)
SellService.OnSold = function(player: Player, count: number)
	LeaderboardService.AddPetsSold(player, count)
	AchievementService.PetsSold(player)
	QuestService.Report(player, "Sold", count)
	scheduleSave(player)
end
ShopService.NeedsFirstEgg = function(player: Player) return TutorialService.IsWaitingFor(player, "EggPurchased") end
ShopService.OnPurchased = function(player: Player, count: number)
	LeaderboardService.AddEggsPurchased(player, count)
	TutorialService.Report(player, "EggPurchased")
	AchievementService.EggPurchased(player)
	QuestService.Report(player, "Bought", count)
	scheduleSave(player)
end
-- Tutorial e conquistas: só acontecimentos que já se concretizaram no servidor
EggService.OnPlanted = function(player: Player)
	TutorialService.Report(player, "EggPlanted")
	AchievementService.EggPlanted(player)
	QuestService.Report(player, "Planted", 1)
end
EggService.OnHatched = function(player: Player, entry)
	TutorialService.Report(player, "EggHatched", entry)
	AchievementService.PetHatched(player)
	TitleService.PetHatched(player)
	if entry.Mutation then TitleService.MutationDiscovered(player, entry.Mutation) end
	QuestService.Report(player, "Hatched", 1, entry.Name)
end
EggService.OnCared = function(player: Player, _, watered: boolean)
	QuestService.Report(player, "Resource", 1)
	if watered then QuestService.Report(player, "Watered", 1) end
end
PetStationService.OnPlaced = function(player: Player)
	TutorialService.Report(player, "PetPlaced")
	AchievementService.PetPlaced(player)
end
InventoryService.OnCoinsEarned = function(player: Player, amount: number, source: string?)
	-- as recompensas das conquistas, do livro e das missões não contam, nem as moedas dadas por um administrador
	if source ~= "Achievement" and source ~= "Collection" and source ~= "Quest" and source ~= "Admin" then AchievementService.CoinsEarned(player, amount) end
	-- para as missões só conta o que se ganha a jogar: animais e vendas (nem prémios, nem moedas dadas por um administrador)
	if source == "Pets" or source == "Sale" then QuestService.Report(player, "Earned", amount) end
	if source == "Pets" then QuestService.Report(player, "PetIncome", amount) end
end
TutorialService.OnCompleted = AchievementService.TutorialCompleted
AchievementService.OnChanged = scheduleSave
RewardService.OnChanged = scheduleSave
TitleService.OnChanged = scheduleSave
QuestService.OnChanged = scheduleSave
TutorialService.OnChanged = scheduleSave
TutorialService.OnImportant = function(player: Player) task.spawn(savePlayer, player, false) end -- fim / saltar: gravar já

-- Descobertas e recompensas do livro: gravar já. Várias seguidas juntam-se (nunca mais do que uma gravação à espera por jogador).
local urgent = {} -- [Player] = "waiting" (já há uma a caminho) | "again" (mudou outra vez entretanto)
local function saveNow(player: Player)
	if urgent[player] then urgent[player] = "again" return end
	urgent[player] = "waiting"
	task.spawn(function()
		repeat
			task.wait(0.3)
			urgent[player] = "waiting"
			savePlayer(player, false)
		until urgent[player] ~= "again" or not player.Parent
		urgent[player] = nil
	end)
end
InventoryService.OnPetAdded = function(player: Player, entry)
	if entry.Bought then return end -- comprado ao Travelling Vendor: só os que nascem entram no Pet Book
	if AchievementService.Discover(player, entry.Name) then QuestService.Report(player, "Discovered", 1, entry.Name) end
end
AchievementService.OnDiscoverySaved = saveNow
CollectionService.OnChanged = saveNow
QuestService.OnClaimed = saveNow
FruitService.OnUsed = saveNow
VendorService.OnEggPurchased = ShopService.OnPurchased -- um ovo comprado é um ovo comprado (conquistas, missões, classificações)
VendorService.OnPurchased = saveNow
AdminService.OnGiven = saveNow -- o que um administrador deu fica gravado já
TradeService.Save = function(player: Player) return savePlayer(player, false) end -- espera pela gravação e diz se correu bem
TradeService.OnChanged = scheduleSave
FruitService.OnCollected = function(player: Player) QuestService.Report(player, "Fruit", 1) end -- (a recolha grava-se em breve: InventoryService.Changed)

---------------------------------------------------------------- Entrar / sair
local function teleportToGarden(player: Player, character: Model)
	local garden = GardenService.GetGarden(player)
	if not garden then return end
	if not character:WaitForChild("HumanoidRootPart", 10) then return end
	task.wait() -- deixa o spawn normal terminar primeiro
	character:PivotTo(GardenService.GetSpawnCFrame(garden))
end

local function onPlayerAdded(player: Player)
	local data, loaded = DataService.Load(player)
	if not player.Parent then
		-- Saiu durante o carregamento: devolver os dados tal como estavam e libertar o bloqueio
		if loaded and data then
			DataService.Save(player, data, true)
		end
		DataService.Forget(player)
		return
	end

	InventoryService.AddPlayer(player, data)
	LeaderboardService.Load(player, data and data.Stats)
	DailyRewardService.Load(player, data and data.DailyRewards)
	FruitService.Load(player, data and data.FruitState) -- antes dos animais pousados (podem ter uma fruta ativa)
	-- Jogador novo = os dados carregaram bem e não havia nada gravado. Se o carregamento falhou não se sabe,
	-- por isso não começa sozinho (exceto no Studio, para se poder testar com o jogo por publicar).
	local isNew = data == nil and (loaded or game:GetService("RunService"):IsStudio())
	TutorialService.Load(player, data and data.Tutorial, isNew)
	AchievementService.Load(player, data and data.Achievements, data)
	RewardService.Load(player, data and data.Rewards) -- antes dos animais pousados (podem ter um acessório)
	TitleService.Load(player, data and data.Titles)
	CollectionService.Load(player, data and data.Collection)
	QuestService.Load(player, data and data.Quests)
	TradeService.Load(player, data and data.TradeHistory)
	if not loaded then
		task.delay(4, function()
			if player.Parent then
				Remotes.Notify:FireClient(player, "Não foi possível carregar os teus dados. O progresso desta sessão não será guardado.")
			end
		end)
	end

	local garden = GardenService.Assign(player)
	if not garden then
		player:Kick("O servidor está cheio. Tenta outro servidor!")
		return
	end
	EggService.RestorePlanted(player, data and data.PlantedEggs)
	PetStationService.Restore(player, data and data.PetStations)
	TutorialService.Begin(player)
	RewardService.Begin(player)
	AchievementService.Begin(player)
	TitleService.Begin(player)
	CollectionService.Begin(player)
	QuestService.Begin(player)
	FruitService.Begin(player)
	TradeService.Begin(player) -- se havia uma troca a meio, acaba-a ou anula-a

	player.CharacterAdded:Connect(function(character)
		teleportToGarden(player, character)
	end)
	if player.Character then
		task.spawn(teleportToGarden, player, player.Character)
	end
end

local function onPlayerRemoving(player: Player)
	TradeService.Leave(player) -- primeiro de tudo: anular a troca e devolver as reservas aos dois
	-- Classificações globais: último envio enquanto a sessão ainda é deste servidor
	LeaderboardService.PublishFinal(player)
	-- Gravar ANTES de limpar o jardim (para incluir os ovos plantados) e libertar o bloqueio
	savePlayer(player, true)
	LeaderboardService.Remove(player)
	DataService.Forget(player)
	pendingSave[player] = nil
	PetStationService.Release(player)
	GardenService.Release(player)
	DailyRewardService.Remove(player)
	TutorialService.Remove(player)
	CollectionService.Remove(player)
	QuestService.Remove(player)
	FruitService.Remove(player)
	TradeService.Remove(player)
	TitleService.Remove(player)
	AchievementService.Remove(player)
	RewardService.Remove(player)
	InventoryService.RemovePlayer(player)
end

Players.PlayerAdded:Connect(onPlayerAdded)
Players.PlayerRemoving:Connect(onPlayerRemoving)
for _, player in Players:GetPlayers() do
	task.spawn(onPlayerAdded, player)
end

-- Gravação automática (também renova o bloqueio da sessão)
task.spawn(function()
	while true do
		task.wait(Config.AutoSaveInterval)
		for _, player in Players:GetPlayers() do
			task.spawn(savePlayer, player, false)
		end
	end
end)

-- Servidor a fechar (ou fim do teste no Studio): gravar todos e libertar os bloqueios
game:BindToClose(function()
	TradeService.Shutdown() -- anular as trocas abertas antes de gravar
	local pending = 0
	for _, player in Players:GetPlayers() do
		pending += 1
		task.spawn(function()
			LeaderboardService.PublishFinal(player)
			savePlayer(player, true)
			pending -= 1
		end)
	end
	local start = os.clock()
	while pending > 0 and os.clock() - start < 25 do
		task.wait(0.1)
	end
end)
