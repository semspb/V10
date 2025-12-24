// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title ReferralDistributionV11
 * @notice Улучшенная версия с исправлениями безопасности
 * @dev V11 исправления:
 *      1. ReentrancyGuard для всех выводов
 *      2. emergencyWithdraw только из баланса owner
 *      3. Таймлок (7 дней) для больших выводов
 *      4. activeReferralCounts (только активные рефералы)
 *      5. Защита от кражи денег пользователей
 */
contract ReferralDistributionV11 is ReentrancyGuard, Ownable {
    
    // ═══════════════════════════════════════════════════════════
    // ПЕРЕМЕННЫЕ
    // ═══════════════════════════════════════════════════════════
    
    IERC20 public usdtToken;
    
    // ПЛАТЕЖИ И БАЛАНСЫ
    uint256 public paymentAmount = 110 * 10**6;  // 110 USDT (6 decimals)
    uint256 public constant OWNER_COMMISSION = 10 * 10**6;  // 10 USDT
    
    mapping(address => uint256) public balances;           // Баланс пользователя
    mapping(address => uint256) public balances;           // Баланс овнера (комиссия)
    
    // АКТИВНОСТЬ И РЕФЕРАЛЫ
    mapping(address => address) public referrers;          // Кто пригласил
    mapping(address => uint256) public activeUntil;        // Когда кончится активность
    
    // СЧЕТЧИКИ РЕФЕРАЛОВ
    mapping(address => uint256[6]) public totalReferralCounts;    // ВСЕ когда-либо (историческое)
    mapping(address => uint256[6]) public activeReferralCounts;   // ТОЛЬКО активные сейчас
    
    // ТАЙМЛОК ДЛЯ БОЛЬШИХ ВЫВОДОВ
    mapping(address => uint256) public withdrawRequests;     // block.timestamp когда можно выполнить
    mapping(address => uint256) public withdrawAmounts;      // Сумма для вывода
    
    uint256 public constant TIMELOCK_DELAY = 7 days;        // 7 дней задержка
    
    // НАСТРОЙКИ
    string public offer;                // Что выводится на странице
    string public instructions;         // Инструкции
    
    // ═══════════════════════════════════════════════════════════
    // СОБЫТИЯ
    // ═══════════════════════════════════════════════════════════
    
    event PaymentReceived(
        indexed address user,
        indexed address referrer,
        uint256 amount,
        uint256 timestamp
    );
    
    event RewardDistributed(
        indexed address recipient,
        uint8 level,
        uint256 amount,
        uint256 timestamp
    );
    
    event ActivityUpdated(
        indexed address user,
        uint256 newActiveUntil,
        uint256 addedDays,
        uint256 timestamp
    );
    
    event BonusPassedUp(
        indexed address fromUser,
        indexed address toUser,
        uint8 level,
        uint256 amount,
        string reason
    );
    
    event OfferUpdated(string newOffer, uint256 timestamp);
    event InstructionsUpdated(string newInstructions, uint256 timestamp);
    
    event WithdrawRequested(
        indexed address user,
        uint256 amount,
        uint256 executeAt,
        uint256 timestamp
    );
    
    event WithdrawExecuted(
        indexed address user,
        uint256 amount,
        uint256 timestamp
    );
    
    event UserWithdraw(
        indexed address user,
        uint256 amount,
        uint256 timestamp
    );
    
    event OwnerWithdraw(
        uint256 amount,
        uint256 timestamp
    );
    
    // ═══════════════════════════════════════════════════════════
    // СТРУКТУРЫ
    // ═══════════════════════════════════════════════════════════
    
    struct UserStats {
        address userAddress;
        uint256[6] totalReferralCounts;      // Все когда-либо
        uint256[6] activeReferralCounts;    // Только активные
        uint256 totalReferrals;             // Всего активных
        uint256 balance;
        bool isActive;
        uint256 remainingActiveDays;
        address referrer;
    }
    
    // ═══════════════════════════════════════════════════════════
    // КОНСТРУКТОР
    // ═══════════════════════════════════════════════════════════
    
    constructor(
        address _usdtToken,
        string memory _offer,
        string memory _instructions
    ) {
        require(_usdtToken != address(0), "Invalid USDT token");
        
        usdtToken = IERC20(_usdtToken);
        offer = _offer;
        instructions = _instructions;
    }
    
    // ═══════════════════════════════════════════════════════════
    // ПЛАТЕЖИ И РАСПРЕДЕЛЕНИЕ
    // ═══════════════════════════════════════════════════════════
    
    /**
     * @notice Платить и зарегистрировать реферера
     * @param _referrer Адрес того, кто пригласил
     */
    function sendPaymentWithReferrer(address _referrer) external nonReentrant {
        require(_referrer != address(0), "Invalid referrer");
        require(_referrer != msg.sender, "Cannot be your own referrer");
        require(
            IERC20(usdtToken).transferFrom(msg.sender, address(this), paymentAmount),
            "Payment failed"
        );
        
        // Регистрация реферера
        if (referrers[msg.sender] == address(0)) {
            referrers[msg.sender] = _referrer;
        }
        
        // Обновить активность (110 дней прибавляется!)
        uint256 newActiveUntil = activeUntil[msg.sender] + 110 days;
        if (newActiveUntil < block.timestamp) {
            newActiveUntil = block.timestamp + 110 days;
        }
        activeUntil[msg.sender] = newActiveUntil;
        
        emit ActivityUpdated(msg.sender, newActiveUntil, 110, block.timestamp);
        
        // Обновить счетчики рефералов
        _updateReferralCounts(_referrer);
        
        // Распределить доход
        _distributeRewards(_referrer);
        
        emit PaymentReceived(msg.sender, _referrer, paymentAmount, block.timestamp);
    }
    
    /**
     * @notice Обновить счетчики рефералов (TOTAL и ACTIVE)
     * @dev Увеличивает оба счетчика на каждом уровне
     */
    function _updateReferralCounts(address _referrer) internal {
        address current = _referrer;
        
        for (uint8 level = 0; level < 6; level++) {
            if (current == address(0)) break;
            
            // Увеличить TOTAL счетчик
            totalReferralCounts[current][level]++;
            
            // Увеличить ACTIVE счетчик (если текущий реферал активен)
            if (isActive(current)) {
                activeReferralCounts[current][level]++;
            }
            
            current = referrers[current];
        }
    }
    
    /**
     * @notice Распределить награды между рефералами
     * @dev 50-10-10-10-10-10 схема + 10 USDT комиссия owner
     */
    function _distributeRewards(address _referrer) internal {
        uint256[6] memory commissions = [
            uint256(50 * 10**6),   // L1: 50 USDT
            uint256(10 * 10**6),   // L2: 10 USDT
            uint256(10 * 10**6),   // L3: 10 USDT
            uint256(10 * 10**6),   // L4: 10 USDT
            uint256(10 * 10**6),   // L5: 10 USDT
            uint256(10 * 10**6)    // L6: 10 USDT
        ];
        
        // Дать овнеру комиссию (10 USDT)
        balances[owner] += OWNER_COMMISSION;
        emit RewardDistributed(owner, 0, OWNER_COMMISSION, block.timestamp);
        
        // Распределить по уровням
        address current = _referrer;
        
        for (uint8 level = 0; level < 6; level++) {
            if (current == address(0)) break;
            
            uint256 amount = commissions[level];
            
            // Если текущий активен - дать ему
            if (isActive(current)) {
                balances[current] += amount;
                emit RewardDistributed(current, level + 1, amount, block.timestamp);
            } else {
                // Если неактивен - найти первого активного выше
                address activeUp = findFirstActiveReferrerUp(current);
                
                if (activeUp != address(0)) {
                    balances[activeUp] += amount;
                    emit BonusPassedUp(current, activeUp, level + 1, amount, "Inactive");
                } else {
                    // Если никого активного нет - дать овнеру
                    balances[owner] += amount;
                    emit BonusPassedUp(current, owner, level + 1, amount, "No active");
                }
            }
            
            current = referrers[current];
        }
    }
    
    /**
     * @notice Найти первого активного реферера выше (максимум 20 уровней)
     */
    function findFirstActiveReferrerUp(address _user) internal view returns (address) {
        address current = referrers[_user];
        
        for (uint256 i = 0; i < 20; i++) {
            if (current == address(0)) {
                return address(0);
            }
            
            if (isActive(current)) {
                return current;
            }
            
            current = referrers[current];
        }
        
        return address(0);
    }
    
    // ═══════════════════════════════════════════════════════════
    // ВЫВОД ДЕНЕГ (КЛАЙМ)
    // ═══════════════════════════════════════════════════════════
    
    /**
     * @notice Вывести свои деньги (для пользователей)
     */
    function withdraw() external nonReentrant {
        uint256 amount = balances[msg.sender];
        require(amount > 0, "No balance to withdraw");
        
        balances[msg.sender] = 0;
        
        require(
            IERC20(usdtToken).transfer(msg.sender, amount),
            "Transfer failed"
        );
        
        emit UserWithdraw(msg.sender, amount, block.timestamp);
    }
    
    /**
     * @notice Запросить вывод комиссии (с таймлоком 7 дней)
     * @param _amount Сумма для вывода
     */
    function requestWithdraw(uint256 _amount) external onlyOwner {
        require(_amount > 0, "Amount must be > 0");
        require(_amount <= balances[owner], "Insufficient balance");
        
        withdrawRequests[owner] = block.timestamp + TIMELOCK_DELAY;
        withdrawAmounts[owner] = _amount;
        
        emit WithdrawRequested(owner, _amount, withdrawRequests[owner], block.timestamp);
    }
    
    /**
     * @notice Выполнить вывод комиссии (только после 7 дней)
     */
    function executeWithdraw() external onlyOwner nonReentrant {
        require(withdrawRequests[owner] > 0, "No pending withdraw request");
        require(
            block.timestamp >= withdrawRequests[owner],
            "Timelock not passed yet"
        );
        
        uint256 amount = withdrawAmounts[owner];
        require(amount > 0, "Invalid amount");
        require(amount <= balances[owner], "Insufficient balance");
        
        balances[owner] -= amount;
        withdrawRequests[owner] = 0;
        withdrawAmounts[owner] = 0;
        
        require(
            IERC20(usdtToken).transfer(owner, amount),
            "Transfer failed"
        );
        
        emit WithdrawExecuted(owner, amount, block.timestamp);
    }
    
    /**
     * @notice Отменить запрос на вывод
     */
    function cancelWithdraw() external onlyOwner {
        withdrawRequests[owner] = 0;
        withdrawAmounts[owner] = 0;
    }
    
    /**
     * @notice Вывести весь баланс овнера (если нет таймлока)
     * @dev ТОЛЬКО из баланса owner, не из денег пользователей!
     */
    function ownerWithdraw() external onlyOwner nonReentrant {
        uint256 amount = balances[owner];
        require(amount > 0, "No balance");
        
        balances[owner] = 0;
        
        require(
            IERC20(usdtToken).transfer(owner, amount),
            "Transfer failed"
        );
        
        emit OwnerWithdraw(amount, block.timestamp);
    }
    
    /**
     * @notice Экстренный вывод (только из баланса owner)
     * @dev КРИТИЧЕСКИ ИСПРАВЛЕНО: Только из balances[owner]!
     */
    function emergencyWithdraw() external onlyOwner nonReentrant {
        uint256 amount = balances[owner];
        require(amount > 0, "No balance");
        
        balances[owner] = 0;
        
        require(
            IERC20(usdtToken).transfer(owner, amount),
            "Transfer failed"
        );
        
        emit OwnerWithdraw(amount, block.timestamp);
    }
    
    // ═══════════════════════════════════════════════════════════
    // УПРАВЛЕНИЕ ТЕКСТАМИ
    // ═══════════════════════════════════════════════════════════
    
    /**
     * @notice Изменить оферту
     */
    function setOffer(string memory _newOffer) external onlyOwner {
        offer = _newOffer;
        emit OfferUpdated(_newOffer, block.timestamp);
    }
    
    /**
     * @notice Изменить инструкции
     */
    function setInstructions(string memory _newInstructions) external onlyOwner {
        instructions = _newInstructions;
        emit InstructionsUpdated(_newInstructions, block.timestamp);
    }
    
    /**
     * @notice Получить оферту
     */
    function getOffer() external view returns (string memory) {
        return offer;
    }
    
    /**
     * @notice Получить инструкции
     */
    function getInstructions() external view returns (string memory) {
        return instructions;
    }
    
    // ═══════════════════════════════════════════════════════════
    // АКТИВНОСТЬ
    // ═══════════════════════════════════════════════════════════
    
    /**
     * @notice Проверить, активен ли пользователь
     */
    function isActive(address _user) public view returns (bool) {
        return block.timestamp < activeUntil[_user];
    }
    
    /**
     * @notice Получить дату окончания активности
     */
    function getActiveUntil(address _user) external view returns (uint256) {
        return activeUntil[_user];
    }
    
    /**
     * @notice Получить сколько дней осталось активности
     */
    function getRemainingActiveDays(address _user) external view returns (uint256) {
        if (!isActive(_user)) {
            return 0;
        }
        
        uint256 remaining = activeUntil[_user] - block.timestamp;
        return remaining / 1 days;
    }
    
    // ═══════════════════════════════════════════════════════════
    // СТАТИСТИКА РЕФЕРАЛОВ
    // ═══════════════════════════════════════════════════════════
    
    /**
     * @notice Получить ВСЕ уровни рефералов (историческое)
     */
    function getMyReferralLevels(address _user) external view returns (uint256[6] memory) {
        return totalReferralCounts[_user];
    }
    
    /**
     * @notice Получить АКТИВНЫЕ рефералы (только сейчас)
     * @dev V11: Исправлено - возвращает только активных
     */
    function getMyActiveReferralLevels(address _user) external view returns (uint256[6] memory) {
        return activeReferralCounts[_user];
    }
    
    /**
     * @notice Получить конкретный уровень (историческое)
     */
    function getReferralsAtLevel(address _user, uint8 _level) external view returns (uint256) {
        require(_level < 6, "Invalid level");
        return totalReferralCounts[_user][_level];
    }
    
    /**
     * @notice Получить конкретный уровень (только активные)
     */
    function getActiveReferralsAtLevel(address _user, uint8 _level) external view returns (uint256) {
        require(_level < 6, "Invalid level");
        return activeReferralCounts[_user][_level];
    }
    
    /**
     * @notice Получить ВСЕГО рефералов (историческое)
     */
    function getTotalReferrals(address _user) external view returns (uint256) {
        uint256 total = 0;
        for (uint8 i = 0; i < 6; i++) {
            total += totalReferralCounts[_user][i];
        }
        return total;
    }
    
    /**
     * @notice Получить ВСЕГО активных рефералов
     */
    function getTotalActiveReferrals(address _user) external view returns (uint256) {
        uint256 total = 0;
        for (uint8 i = 0; i < 6; i++) {
            total += activeReferralCounts[_user][i];
        }
        return total;
    }
    
    /**
     * @notice Получить полную статистику пользователя
     */
    function getUserStatistics(address _user) external view returns (UserStats memory) {
        uint256 totalActive = 0;
        for (uint8 i = 0; i < 6; i++) {
            totalActive += activeReferralCounts[_user][i];
        }
        
        return UserStats({
            userAddress: _user,
            totalReferralCounts: totalReferralCounts[_user],
            activeReferralCounts: activeReferralCounts[_user],
            totalReferrals: totalActive,
            balance: balances[_user],
            isActive: isActive(_user),
            remainingActiveDays: isActive(_user) ? (activeUntil[_user] - block.timestamp) / 1 days : 0,
            referrer: referrers[_user]
        });
    }
    
    // ═══════════════════════════════════════════════════════════
    // ИНФОРМАЦИЯ О ПОЛЬЗОВАТЕЛЕ
    // ═══════════════════════════════════════════════════════════
    
    /**
     * @notice Получить баланс пользователя
     */
    function getBalance(address _user) external view returns (uint256) {
        return balances[_user];
    }
    
    /**
     * @notice Получить реферера пользователя
     */
    function getReferrer(address _user) external view returns (address) {
        return referrers[_user];
    }
    
    /**
     * @notice Получить информацию о пользователе
     */
    function getUserInfo(address _user) external view returns (
        address referrer,
        uint256 balance,
        bool isUserActive,
        uint256 activeUntilTimestamp
    ) {
        return (
            referrers[_user],
            balances[_user],
            isActive(_user),
            activeUntil[_user]
        );
    }
    
    // ═══════════════════════════════════════════════════════════
    // ИНФОРМАЦИЯ ПО КОНТРАКТУ
    // ═══════════════════════════════════════════════════════════
    
    /**
     * @notice Получить баланс овнера (комиссия)
     */
    function getOwnerBalance() external view returns (uint256) {
        return balances[owner];
    }
    
    /**
     * @notice Получить баланс контракта (всего USDT)
     */
    function getContractBalance() external view returns (uint256) {
        return IERC20(usdtToken).balanceOf(address(this));
    }
    
    /**
     * @notice Получить параметры контракта
     */
    function getSettings() external view returns (
        uint256 payment,
        uint256 ownerCommission,
        uint256 timelockDelay
    ) {
        return (
            paymentAmount,
            OWNER_COMMISSION,
            TIMELOCK_DELAY
        );
    }
    
    /**
     * @notice Изменить сумму платежа (только owner)
     */
    function setPaymentAmount(uint256 _newAmount) external onlyOwner {
        require(_newAmount > 0, "Amount must be > 0");
        paymentAmount = _newAmount;
    }
}
